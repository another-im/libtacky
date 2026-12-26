# proxy.tcl - an account's SOCKS5 proxy, as the account stores it and as
# every connection it makes goes through it: the XMPP link (conn's -proxy,
# tacky::core::stream's proxy) and every HTTP transfer of the account
# (httptransfer.tcl, tacky::http's spec key `proxy`). Pure procedures: no
# account, no store, no network.
#
#   ::tacky::xmpp::proxy::parse URL      -> {host H port N username U password W}, "" for none
#   ::tacky::xmpp::proxy::endpoint URL   -> "host:port", the login left out; "" for none
#   ::tacky::xmpp::proxy::without_password URL -> URL, its login's name kept alone
#   ::tacky::xmpp::proxy::route URL TOR KEY ?I2P?  -> the proxy a connection
#                                           is handed, as parse answers it
#
# URL is "socks5://[user:pass@]host:port" (an IPv6 host in brackets) or ""
# for none; parse raises on anything else, which is how account.tcl refuses
# a value before it is stored. Through a proxy nothing falls back to a direct
# connection, and the hosts are named to it, to be resolved there.
#
# Tor is a SOCKS5 proxy too. With TOR set, route answers Tor at URL or, when
# URL is "", at 127.0.0.1:9050. Tor keeps streams that log in differently on
# circuits of their own (IsolateSOCKSAuth, its default), so an account whose
# URL names no login is given one: random, the same for every KEY (the
# account's JID) for the life of the process, and unrelated to it, so two
# accounts never share a circuit and the exit sees no name. A login in URL
# is used as given, which lets accounts share one on purpose.
#
# I2P is reached the same way, through its router's SOCKS proxy. With I2P
# set (and TOR not: an account takes one or the other), route answers it at
# URL or, when URL is "", at 127.0.0.1:4447, where i2pd's and Java I2P's
# listen by default; the .i2p or .b32.i2p name of the server is resolved
# there. No login is made up: I2P's SOCKS proxies offer only the
# no-authentication method (i2pd closes a client that insists on a login)
# and keep no streams apart by one. A login in URL is used as given.

namespace eval ::tacky::xmpp::proxy {
    # Where Tor listens when the account names no address for it.
    variable TOR_DEFAULT socks5://127.0.0.1:9050
    # Where I2P's SOCKS proxy listens when the account names no address.
    variable I2P_DEFAULT socks5://127.0.0.1:4447
    # KEY -> the made-up login that keeps it on circuits of its own.
    variable Isolation
    array set Isolation {}
}

proc ::tacky::xmpp::proxy::parse {url} {
    if {$url eq ""} { return "" }
    if {![regsub {^socks5://} $url {} rest]} {
        error "Invalid proxy: it must start with socks5://"
    }
    set user ""
    set pass ""
    set at [string last @ $rest]
    if {$at >= 0} {
        set cred [string range $rest 0 [expr {$at - 1}]]
        set rest [string range $rest [expr {$at + 1}] end]
        set colon [string first : $cred]
        if {$colon >= 0} {
            set user [string range $cred 0 [expr {$colon - 1}]]
            set pass [string range $cred [expr {$colon + 1}] end]
        } else {
            set user $cred
        }
    }
    if {[string index $rest 0] eq "\["} {
        set close [string first "\]" $rest]
        if {$close < 0} { error "Invalid proxy: an unterminated IPv6 address" }
        set host [string range $rest 1 [expr {$close - 1}]]
        set tail [string range $rest [expr {$close + 1}] end]
        if {[string index $tail 0] ne ":"} { error "Invalid proxy: no port" }
        set port [string range $tail 1 end]
    } else {
        set colon [string last : $rest]
        if {$colon < 0} { error "Invalid proxy: no port" }
        set host [string range $rest 0 [expr {$colon - 1}]]
        set port [string range $rest [expr {$colon + 1}] end]
    }
    if {$host eq "" || [string match {*[/?#]*} $host]} {
        error "Invalid proxy: no host"
    }
    if {![string is integer -strict $port] || $port < 1 || $port > 65535} {
        error "Invalid proxy: the port must be 1 to 65535"
    }
    # RFC 1929 gives each a byte of length.
    if {[string length [encoding convertto utf-8 $user]] > 255
            || [string length [encoding convertto utf-8 $pass]] > 255} {
        error "Invalid proxy: the username and the password are 255 bytes at most"
    }
    return [dict create host $host port [scan $port %d] username $user password $pass]
}

# URL with its login's password left out, the name kept.
proc ::tacky::xmpp::proxy::without_password {url} {
    regsub {^(socks5://[^:]*):.*(@[^@]*)$} $url {\1\2}
}

proc ::tacky::xmpp::proxy::endpoint {url} {
    if {$url eq ""} { return "" }
    set p [parse $url]
    set host [dict get $p host]
    if {[string first : $host] >= 0} { set host "\[$host\]" }
    return $host:[dict get $p port]
}

proc ::tacky::xmpp::proxy::route {url tor key {i2p 0}} {
    variable TOR_DEFAULT
    variable I2P_DEFAULT
    variable Isolation
    if {!$tor} {
        if {$i2p && $url eq ""} { set url $I2P_DEFAULT }
        return [parse $url]
    }
    if {$url eq ""} { set url $TOR_DEFAULT }
    set p [parse $url]
    if {[dict get $p username] ne "" || [dict get $p password] ne ""} {
        return $p
    }
    if {![info exists Isolation($key)]} {
        package require tacky::crypto
        set Isolation($key) [binary encode hex [tacky::crypto::random 16]]
    }
    dict set p username $Isolation($key)
    dict set p password $Isolation($key)
    return $p
}
