# XEP-0065 SOCKS5 Bytestreams: what the Jingle SOCKS5 transport (XEP-0260,
# jinglefile.tcl's `socks5`) stands on. Not a module of the client and not on
# the wire: jinglefile makes one of these and is its only caller. It knows
# nothing of sessions, files or Jingle; it finds the server's proxies, keeps
# a listener for the direct candidates, dials a candidate and speaks SOCKS5
# on both ends, and activates a stream at a proxy.
#
#   $s5b available                       1 when this build has sockets
#   $s5b proxies CB ?REFRESH?            {*}CB {{jid J host H port N} ...}: the
#       streamhost proxies the account's server lists (XEP-0065 §4: its disco
#       items with the identity proxy/bytestreams, each asked for its
#       streamhost), in the server's order; kept for the stream, asked again
#       after a fresh one (or with REFRESH 1); {} when it lists none
#   $s5b local_addresses CB              {*}CB {ADDR ...}: this device's address
#       on the route to the account's server (see LocalAddresses); {} through
#       a proxy, or when the route cannot be learnt
#   $s5b listen ADDRS DSTADDR CB         -> PORT, 0 when no listener could be
#       had: a listener on each of ADDRS (on the port range of the setting
#       `file_transfer_ports`, or one the system gives), and the first peer
#       that connects asking for DSTADDR is answered success and handed over:
#       {*}CB CHAN. Any other DST.ADDR is refused. One CB per DSTADDR.
#   $s5b unlisten DSTADDR                the listener closes with its last
#   $s5b dial HOST PORT DSTADDR CB ?-proxy ROUTE? ?-timeout MS? ?-remote BOOL?
#       -> TOKEN: connect (through ROUTE, the account's SOCKS5 proxy, when
#       given) and ask the streamhost for DSTADDR; {*}CB ok CHAN, or {*}CB
#       error TEXT. -remote 1 (a direct connect only) dials no address of
#       this device that HOST resolves to: a peer's candidate never has us
#       probe our own ports, however its address is spelt
#   $s5b cancel TOKEN                    a dial still running ends, CB unheard
#   $s5b activate PROXY SID TARGET CB    XEP-0065 §6.3's <activate/>: {*}CB ok
#       or {*}CB error TEXT
#   ::tacky_s5b::dstaddr SID REQUESTER TARGET   SHA1(SID + REQUESTER + TARGET),
#       lower-case hex, the DST.ADDR of XEP-0065 §5.3.2 and XEP-0260 §2.2
#
# A CHAN handed to a CB is the caller's: binary, non-blocking, no handler.
#
# The listener (the direct candidates' far end) is never on 0.0.0.0: it
# binds the addresses jinglefile hands it, the ones local_addresses found,
# and only while a session wants it; a connection that has not finished its
# handshake within HANDSHAKE_MS is closed. At most MAX_HANDSHAKES are in
# handshake at once, MAX_HANDSHAKES_PER_ADDR of them from one address: a
# connection past either cap closes the oldest one in handshake (of that
# address, or of all), so silent connections hold no slot the real peer
# needs, from one address or from many.
# Only the no-authentication method is offered and accepted (XEP-0065 §5.3:
# the hash is the stream's whole authentication); CONNECT with an ATYP 3
# DST.ADDR of forty hex characters and port 0 is the one request answered.

package require sha1

tacky::type tacky_s5b {
    option -client -readonly yes

    typevariable NS http://jabber.org/protocol/bytestreams
    typevariable NS_INFO http://jabber.org/protocol/disco#info
    typevariable IQ_TIMEOUT_MS 10000
    typevariable DIAL_TIMEOUT_MS 5000
    typevariable HANDSHAKE_MS 10000
    typevariable MAX_HANDSHAKES 16
    typevariable MAX_HANDSHAKES_PER_ADDR 2
    typevariable PROBE_TIMEOUT_MS 5000
    # The addresses local_addresses answers, for the suites (a mock conn has
    # no route to probe): a dict of an account's bare JID, or `*` for any,
    # to its list.
    typevariable LocalAddressesForTest {}

    variable client
    variable Proxies ""        ;# the found ones; "" until asked on this stream
    variable ProxyWaiters {}
    variable ProxyGen 0
    variable Discovering 0
    variable Local ""          ;# the probe's answer, "" until asked
    variable LocalWaiters {}
    variable Probing 0
    variable Servers           ;# addr -> server channel
    variable Expect            ;# dstaddr -> CB
    variable Hands             ;# chan -> dict buf state timer addr seq
    variable HandSeq 0
    variable Dials             ;# token -> dict
    variable DialCount 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        array set Servers {}
        array set Expect {}
        array set Hands {}
        array set Dials {}
        $client bus subscribe $self <Ready> [mymethod OnFreshStream]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        foreach token [array names Dials] { catch {$self cancel $token} }
        foreach chan [array names Hands] { catch {$self DropHand $chan} }
        foreach addr [array names Servers] { catch {close $Servers($addr)} }
        cancel_instance_timers $selfns
    }

    # A fresh stream may be on another server, and on another route.
    method OnFreshStream {args} {
        set Proxies ""
        incr ProxyGen
        set Discovering 0
        set Local ""
    }

    method available {} {
        if {[info commands ::tacky::core::net::socket::connect] eq ""} {
            catch {package require tacky::core}
        }
        return [expr {[info commands ::tacky::core::net::socket::connect] ne ""
            && [info commands ::socket] ne ""}]
    }

    # =====================================================================
    # The server's proxies (XEP-0065 §4)
    # =====================================================================

    method proxies {cb {refresh 0}} {
        if {$refresh} {
            set Proxies ""
            incr ProxyGen
            set Discovering 0
        }
        if {$Proxies ne ""} {
            {*}$cb [lindex $Proxies 1]
            return
        }
        lappend ProxyWaiters $cb
        if {$Discovering} return
        set Discovering 1
        set gen $ProxyGen
        $client disco collect [jid domain [$client cget -jid]] "" \
            [mymethod OnItems $gen] [mymethod OnItemsFailed $gen] 0
    }

    method OnItemsFailed {gen message} {
        if {$gen != $ProxyGen} return
        jlog debug "SOCKS5 proxies: the server lists nothing ($message)"
        $self ProxiesFound $gen {}
    }

    # Each item asked disco#info; a proxy/bytestreams one asked its
    # streamhost. The answers are kept by index, so the list keeps the
    # server's order however they land.
    method OnItems {gen items} {
        if {$gen != $ProxyGen} return
        set jids {}
        foreach it $items {
            if {[dict get $it node] eq ""} { lappend jids [dict get $it jid] }
        }
        set st [dict create left [llength $jids] found {}]
        set ProxyState($gen) $st
        if {[llength $jids] == 0} {
            $self ProxiesFound $gen {}
            return
        }
        set i 0
        foreach ij $jids {
            $client iq request -type get -to $ij -timeout $IQ_TIMEOUT_MS \
                -payload [j query -ns $NS_INFO] \
                -command [mymethod OnInfo $gen [incr i] $ij]
        }
    }
    variable ProxyState -array {}

    method OnInfo {gen idx ij stanza} {
        if {$gen != $ProxyGen || ![info exists ProxyState($gen)]} return
        set proxy 0
        if {[xsearch $stanza -get @type] eq "result"} {
            xsearch $stanza query identity -script id {
                if {[xsearch $id -get @category] eq "proxy"
                        && [xsearch $id -get @type] eq "bytestreams"} { set proxy 1 }
            }
        }
        if {!$proxy} {
            $self ProxyAnswered $gen
            return
        }
        $client iq request -type get -to $ij -timeout $IQ_TIMEOUT_MS \
            -payload [j query -ns $NS] \
            -command [mymethod OnStreamhost $gen $idx $ij]
    }

    method OnStreamhost {gen idx ij stanza} {
        if {$gen != $ProxyGen || ![info exists ProxyState($gen)]} return
        if {[xsearch $stanza -get @type] eq "result"} {
            foreach sh [xsearch $stanza query streamhost] {
                set host [xsearch $sh -get @host]
                set port [xsearch $sh -get @port]
                set shj [xsearch $sh -get @jid]
                if {$shj eq ""} { set shj $ij }
                if {$host eq "" || ![string is integer -strict $port] || $port < 1 || $port > 65535} continue
                # A streamhost is the proxy itself (ejabberd names it with
                # a resource of its own, proxy.example.org/123): one of
                # another JID would have us activate somewhere else.
                if {![jid valid $shj] || ![string equal -nocase [jid bare $shj] [jid bare $ij]]} continue
                dict set ProxyState($gen) found $idx [dict create jid $shj host $host port [scan $port %d]]
                break
            }
        } else {
            jlog debug "SOCKS5 proxy $ij gave no streamhost"
        }
        $self ProxyAnswered $gen
    }

    method ProxyAnswered {gen} {
        dict incr ProxyState($gen) left -1
        if {[dict get $ProxyState($gen) left] > 0} return
        set found [dict get $ProxyState($gen) found]
        set out {}
        foreach idx [lsort -integer [dict keys $found]] { lappend out [dict get $found $idx] }
        $self ProxiesFound $gen $out
    }

    method ProxiesFound {gen list} {
        unset -nocomplain ProxyState($gen)
        if {$gen != $ProxyGen} return
        set Discovering 0
        set Proxies [list ok $list]
        set waiters $ProxyWaiters
        set ProxyWaiters {}
        foreach cb $waiters {
            if {[catch {{*}$cb $list} err]} { jlog warn "SOCKS5 proxies: $err" }
        }
    }

    # =====================================================================
    # This device's addresses
    # =====================================================================

    # The address the route to the account's server leaves from: a TCP
    # connect to the server's endpoint (the stream core's link), whose
    # local end is read and the connection closed. That is the interface a
    # peer on the same network, or one the server sees beside us, can
    # reach; it is what Tcl alone can learn without listing interfaces.
    # Through a proxy there is none (the route is the proxy's), and none
    # is looked for.
    method local_addresses {cb} {
        foreach k [list [jid bare [$client cget -jid]] *] {
            if {[dict exists $LocalAddressesForTest $k]} {
                {*}$cb [dict get $LocalAddressesForTest $k]
                return
            }
        }
        if {![catch {$client cget -proxy} route] && $route ne ""} {
            {*}$cb {}
            return
        }
        if {$Local ne ""} {
            {*}$cb [lindex $Local 1]
            return
        }
        lappend LocalWaiters $cb
        if {$Probing} return
        set link {}
        catch {set link [dict get [$client conn status] link]}
        set host [expr {[dict exists $link host] ? [dict get $link host] : ""}]
        set port [expr {[dict exists $link port] ? [dict get $link port] : 0}]
        if {$host eq "" || ![string is integer -strict $port] || $port < 1 || ![$self available]} {
            $self LocalFound {}
            return
        }
        set Probing 1
        if {[catch {::tacky::core::net::socket::connect $host $port \
                -timeout $PROBE_TIMEOUT_MS -command [mymethod OnProbe]} err]} {
            $self LocalFound {}
        }
    }

    method OnProbe {token result} {
        set addrs {}
        if {[dict get $result ok]} {
            set chan [dict get $result channel]
            if {![catch {fconfigure $chan -sockname} sn]} {
                set a [s5b_normalize_ip [lindex $sn 0]]
                if {$a ne "" && ![s5b_ip_is_unspecified $a]} { lappend addrs $a }
            }
            catch {close $chan}
        }
        $self LocalFound $addrs
    }

    method LocalFound {addrs} {
        set Probing 0
        set Local [list ok $addrs]
        set waiters $LocalWaiters
        set LocalWaiters {}
        foreach cb $waiters {
            if {[catch {{*}$cb $addrs} err]} { jlog warn "SOCKS5 addresses: $err" }
        }
    }

    # =====================================================================
    # The listener (the far end of our direct candidates)
    # =====================================================================

    method listen {addrs dstaddr cb} {
        if {![$self available]} { return 0 }
        set port 0
        foreach addr $addrs {
            if {![info exists Servers($addr)] && [catch {$self OpenServer $addr} err]} {
                jlog inform "SOCKS5 listener on $addr: $err"
                continue
            }
            if {$port == 0} { set port [lindex [fconfigure $Servers($addr) -sockname] 2] }
        }
        if {$port == 0} { return 0 }
        set Expect($dstaddr) $cb
        return $port
    }

    method unlisten {dstaddr} {
        unset -nocomplain Expect($dstaddr)
        if {[array size Expect] > 0} return
        foreach addr [array names Servers] {
            catch {close $Servers($addr)}
            unset Servers($addr)
        }
    }

    # The port range of the setting `file_transfer_ports` ("LOW-HIGH", or one
    # port), else a port the system picks. Every listener the range allows
    # is tried in turn; the first that binds is the one.
    method OpenServer {addr} {
        lassign [$self PortRange] lo hi
        set last ""
        for {set p $lo} {$p <= $hi} {incr p} {
            if {![catch {socket -server [mymethod OnAccept] -myaddr $addr $p} srv]} {
                set Servers($addr) $srv
                return $srv
            }
            set last $srv
        }
        error $last
    }

    method PortRange {} {
        set v [string trim [tacky_setting_get $client file_transfer_ports ""]]
        if {[regexp {^(\d+)(?:\s*-\s*(\d+))?$} $v -> lo hi]} {
            if {$hi eq ""} { set hi $lo }
            scan $lo %d lo
            scan $hi %d hi
            if {$lo >= 1 && $hi <= 65535 && $lo <= $hi} {
                return [list $lo [expr {min($hi, $lo + 255)}]]
            }
        }
        return {0 0}
    }

    method OnAccept {chan addr port} {
        if {[array size Expect] == 0} {
            catch {close $chan}
            return
        }
        set addr [s5b_normalize_ip $addr]
        set same [lmap c [array names Hands] {
            expr {[dict get $Hands($c) addr] eq $addr ? $c : [continue]}
        }]
        if {[llength $same] >= $MAX_HANDSHAKES_PER_ADDR} {
            $self DropHand [$self OldestHand $same]
        } elseif {[array size Hands] >= $MAX_HANDSHAKES} {
            $self DropHand [$self OldestHand [array names Hands]]
        }
        fconfigure $chan -blocking 0 -translation binary -buffering none
        set Hands($chan) [dict create buf "" state greet addr $addr seq [incr HandSeq] \
            timer [tacky::clock after $HANDSHAKE_MS [mymethod DropHand $chan]]]
        fileevent $chan readable [mymethod OnHandReadable $chan]
    }

    # Of the connections $chans in handshake, the one accepted first.
    method OldestHand {chans} {
        set oldest ""
        foreach c $chans {
            if {$oldest eq "" || [dict get $Hands($c) seq] < [dict get $Hands($oldest) seq]} { set oldest $c }
        }
        return $oldest
    }

    method DropHand {chan} {
        if {[info exists Hands($chan)]} {
            catch {tacky::clock after cancel [dict get $Hands($chan) timer]}
            unset Hands($chan)
        }
        catch {close $chan}
    }

    # The server side of the handshake, as bytes come.
    method OnHandReadable {chan} {
        if {![info exists Hands($chan)]} return
        if {[catch {read $chan} data] || ($data eq "" && [eof $chan])} {
            $self DropHand $chan
            return
        }
        dict append Hands($chan) buf $data
        set buf [dict get $Hands($chan) buf]
        if {[dict get $Hands($chan) state] eq "greet"} {
            if {[string length $buf] < 2} return
            binary scan $buf cucu ver n
            if {$ver != 5 || $n < 1} { $self DropHand $chan; return }
            if {[string length $buf] < 2 + $n} return
            binary scan [string range $buf 2 [expr {1 + $n}]] cu* methods
            if {0 ni $methods} {
                catch {puts -nonewline $chan [binary format cc 5 255]}
                $self DropHand $chan
                return
            }
            if {[catch {puts -nonewline $chan [binary format cc 5 0]}]} {
                $self DropHand $chan
                return
            }
            set buf [string range $buf [expr {2 + $n}] end]
            dict set Hands($chan) buf $buf
            dict set Hands($chan) state request
        }
        if {[string length $buf] < 5} return
        binary scan $buf cucucucucu ver cmd rsv atyp len
        if {$ver != 5 || $cmd != 1 || $atyp != 3} {
            $self RefuseHand $chan 7
            return
        }
        if {[string length $buf] < 5 + $len + 2} return
        set dst [string range $buf 5 [expr {4 + $len}]]
        binary scan [string range $buf [expr {5 + $len}] [expr {6 + $len}]] Su dport
        if {$len != 40 || ![info exists Expect($dst)]} {
            # XEP-0065 §5.3.3: a hash the streamhost does not expect is a
            # connection it refuses.
            $self RefuseHand $chan 5
            return
        }
        set cb $Expect($dst)
        unset Expect($dst)
        set reply [binary format ccccc 5 0 0 3 40]$dst[binary format S 0]
        catch {tacky::clock after cancel [dict get $Hands($chan) timer]}
        unset Hands($chan)
        fileevent $chan readable {}
        if {[catch {puts -nonewline $chan $reply; flush $chan} err]} {
            catch {close $chan}
            return
        }
        if {[catch {{*}$cb $chan} err]} {
            jlog warn "SOCKS5 listener: $err"
            catch {close $chan}
        }
    }

    method RefuseHand {chan code} {
        catch {puts -nonewline $chan [binary format ccccc 5 $code 0 1 0][binary format cccS 0 0 0 0]}
        $self DropHand $chan
    }

    # =====================================================================
    # Dialling a streamhost (the client side of the handshake)
    # =====================================================================

    method dial {host port dstaddr cb args} {
        array set opts [list -proxy "" -timeout $DIAL_TIMEOUT_MS -remote 0]
        array set opts $args
        set token s5b[incr DialCount]
        set Dials($token) [dict create cb $cb dstaddr $dstaddr chan "" buf "" state connect \
            conn "" timer [tacky::clock after $opts(-timeout) [mymethod DialFailed $token "no answer within [expr {$opts(-timeout) / 1000}] s"]]]
        set h [string trim $host {[]}]
        # Through a proxy the proxy resolves HOST, and what it reaches is its
        # own host's: -remote is the direct connect's alone.
        set how [expr {$opts(-proxy) ne "" ? [list -proxy $opts(-proxy)]
            : [list -remote [expr {$opts(-remote) ? 1 : 0}]]}]
        if {[catch {::tacky::core::net::socket::connect $h $port -timeout $opts(-timeout) \
                {*}$how -command [mymethod OnDialed $token]} conn]} {
            tacky::clock after 0 [mymethod DialFailed $token $conn]
            return $token
        }
        dict set Dials($token) conn $conn
        return $token
    }

    method cancel {token} {
        if {![info exists Dials($token)]} return
        set d $Dials($token)
        unset Dials($token)
        catch {tacky::clock after cancel [dict get $d timer]}
        if {[dict get $d chan] ne ""} { catch {close [dict get $d chan]} }
        if {[dict get $d conn] ne ""} { catch {::tacky::core::net::socket::cancel [dict get $d conn]} }
    }

    method OnDialed {token conn result} {
        if {![info exists Dials($token)]} {
            if {[dict get $result ok]} { catch {close [dict get $result channel]} }
            return
        }
        dict set Dials($token) conn ""
        if {![dict get $result ok]} {
            $self DialFailed $token [dict get $result error]
            return
        }
        set chan [dict get $result channel]
        dict set Dials($token) chan $chan
        fconfigure $chan -blocking 0 -translation binary -buffering none
        dict set Dials($token) state greet
        if {[catch {puts -nonewline $chan [binary format ccc 5 1 0]} err]} {
            $self DialFailed $token $err
            return
        }
        fileevent $chan readable [mymethod OnDialReadable $token]
    }

    method OnDialReadable {token} {
        if {![info exists Dials($token)]} return
        set chan [dict get $Dials($token) chan]
        if {[catch {read $chan} data] || ($data eq "" && [eof $chan])} {
            $self DialFailed $token "the streamhost closed the connection"
            return
        }
        dict append Dials($token) buf $data
        set buf [dict get $Dials($token) buf]
        if {[dict get $Dials($token) state] eq "greet"} {
            if {[string length $buf] < 2} return
            binary scan $buf cucu ver method
            if {$ver != 5 || $method != 0} {
                $self DialFailed $token "the streamhost takes no unauthenticated connection"
                return
            }
            set dst [dict get $Dials($token) dstaddr]
            set req [binary format ccccc 5 1 0 3 [string length $dst]]$dst[binary format S 0]
            if {[catch {puts -nonewline $chan $req} err]} {
                $self DialFailed $token $err
                return
            }
            set buf [string range $buf 2 end]
            dict set Dials($token) buf $buf
            dict set Dials($token) state reply
        }
        if {[string length $buf] < 5} return
        binary scan $buf cucucucucu ver rep rsv atyp first
        if {$ver != 5 || $rep != 0} {
            $self DialFailed $token "the streamhost refused the stream (SOCKS5 reply $rep)"
            return
        }
        switch -- $atyp {
            1 { set need [expr {4 + 4 + 2}] }
            4 { set need [expr {4 + 16 + 2}] }
            3 { set need [expr {4 + 1 + $first + 2}] }
            default {
                $self DialFailed $token "a SOCKS5 reply of address type $atyp"
                return
            }
        }
        if {[string length $buf] < $need} return
        # Anything past the reply would be the stream's own bytes, which no
        # side sends before the transport is chosen.
        set d $Dials($token)
        unset Dials($token)
        catch {tacky::clock after cancel [dict get $d timer]}
        fileevent $chan readable {}
        if {[catch {{*}[dict get $d cb] ok $chan} err]} {
            jlog warn "SOCKS5 dial: $err"
            catch {close $chan}
        }
    }

    method DialFailed {token why} {
        if {![info exists Dials($token)]} return
        set cb [dict get $Dials($token) cb]
        $self cancel $token
        if {[catch {{*}$cb error $why} err]} { jlog warn "SOCKS5 dial: $err" }
    }

    # =====================================================================
    # Activation (XEP-0065 §6.3)
    # =====================================================================

    method activate {proxy sid target cb} {
        $client iq request -type set -to $proxy -timeout $IQ_TIMEOUT_MS \
            -payload [j query -ns $NS -sid $sid { j activate -body $target }] \
            -command [mymethod OnActivated $cb]
    }

    method OnActivated {cb stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            {*}$cb ok
            return
        }
        set cond [dict get [::tacky::xmpp::stanza_error $stanza] condition]
        {*}$cb error "the proxy refused the activation ($cond)"
    }
}

# SHA1(SID + REQUESTER + TARGET) as XEP-0065 §5.3.2 has it, lower-case hex.
proc ::tacky_s5b::dstaddr {sid requester target} {
    return [string tolower [::sha1::sha1 -hex [encoding convertto utf-8 "$sid$requester$target"]]]
}

# An address as -sockname gives it, without an IPv4-mapped prefix or a zone.
proc s5b_normalize_ip {a} {
    regsub {%.*$} $a {} a
    if {[regexp -nocase {^::ffff:(\d+\.\d+\.\d+\.\d+)$} $a -> v4]} { set a $v4 }
    return $a
}

proc s5b_ip_is_unspecified {a} {
    return [expr {$a in {0.0.0.0 :: 0:0:0:0:0:0:0:0}}]
}

# Whether $a, as text, names this device: the name localhost (or one
# under it), or an address literal of the loopback or the unspecified
# address in any spelling a resolver takes (inet_aton's `0`, `2130706433`,
# `0x7f.1`; `0:0:0:0:0:0:0:1`, `0::1`; IPv4-mapped `::ffff:7f00:1`,
# IPv4-compatible `::127.0.0.1`). The
# fast path: a name that resolves to the loopback is the dial's to refuse
# (`dial -remote`).
proc s5b_ip_is_loopback {a} {
    set a [string tolower [string trim $a {[]}]]
    regsub {%.*$} $a {} a
    if {$a eq "localhost" || [string match *.localhost $a] || [string match *.localhost. $a]
            || $a eq "localhost."} { return 1 }
    set v4 [s5b_ipv4_value $a]
    if {$v4 eq "" && [set w [s5b_ipv6_words $a]] ne ""} {
        if {[lrange $w 0 6] eq {0 0 0 0 0 0 0} && [lindex $w 7] in {0 1}} { return 1 }
        set low [expr {([lindex $w 6] << 16) | [lindex $w 7]}]
        if {[lrange $w 0 5] eq {0 0 0 0 0 65535}} { set v4 $low }
        # IPv4-compatible (deprecated), the loopback only.
        if {[lrange $w 0 5] eq {0 0 0 0 0 0} && ($low >> 24) == 127} { return 1 }
    }
    if {$v4 eq ""} { return 0 }
    return [expr {($v4 >> 24) in {0 127}}]
}

# An IPv4 literal as inet_aton reads it (one to four parts, each decimal,
# 0x hexadecimal or 0 octal), its 32-bit value; "" for anything else.
proc s5b_ipv4_value {a} {
    set parts [split $a .]
    set n [llength $parts]
    if {$n < 1 || $n > 4} { return "" }
    set vals {}
    foreach p $parts {
        if {[string length $p] > 12} { return "" }
        if {[regexp {^0x([0-9a-f]*)$} $p -> hex]} {
            set v [expr {$hex eq "" ? 0 : [scan $hex %llx]}]
        } elseif {[regexp {^0[0-7]*$} $p]} {
            set v [scan $p %llo]
        } elseif {[regexp {^[1-9][0-9]*$} $p]} {
            set v [scan $p %lld]
        } else {
            return ""
        }
        lappend vals $v
    }
    set last [lindex $vals end]
    set lead [lrange $vals 0 end-1]
    foreach v $lead { if {$v > 255} { return "" } }
    if {$last >= (1 << (8 * (4 - [llength $lead])))} { return "" }
    set out 0
    set shift 24
    foreach v $lead {
        set out [expr {$out | ($v << $shift)}]
        incr shift -8
    }
    return [expr {$out | $last}]
}

# An IPv6 literal's eight 16-bit words (a dotted IPv4 tail taken as two),
# "" when $a is none.
proc s5b_ipv6_words {a} {
    if {[string first : $a] < 0 || ![regexp {^[0-9a-f:.]+$} $a]} { return "" }
    set tail {}
    if {[regexp {^(.*:)(\d+\.\d+\.\d+\.\d+)$} $a -> head quad]} {
        set q [split $quad .]
        foreach o $q { if {[string length $o] > 3 || $o > 255} { return "" } }
        lassign [lmap o $q {scan $o %d}] o1 o2 o3 o4
        set tail [list [expr {($o1 << 8) | $o2}] [expr {($o3 << 8) | $o4}]]
        set a [expr {[string match *:: $head] ? $head : [string range $head 0 end-1]}]
    }
    set dbl [regexp -all {::} $a]
    if {$dbl > 1} { return "" }
    set groups {}
    foreach side [expr {$dbl ? [split [string map {:: |} $a] |] : [list $a]}] {
        set g {}
        if {$side ne ""} {
            foreach h [split $side :] {
                if {![regexp {^[0-9a-f]{1,4}$} $h]} { return "" }
                lappend g [scan $h %x]
            }
        }
        lappend groups $g
    }
    if {$dbl} {
        lassign $groups l r
        set fill [expr {8 - [llength $l] - [llength $r] - [llength $tail]}]
        if {$fill < 1} { return "" }
        set w [list {*}$l {*}[lrepeat $fill 0] {*}$r {*}$tail]
    } else {
        set w [list {*}[lindex $groups 0] {*}$tail]
    }
    return [expr {[llength $w] == 8 ? $w : ""}]
}

# An address a candidate must never name: unspecified, multicast or
# broadcast. A name is not judged here (it resolves later).
proc s5b_ip_is_unusable {a} {
    set a [s5b_normalize_ip [string trim $a {[]}]]
    if {[s5b_ip_is_unspecified $a] || $a eq "255.255.255.255"} { return 1 }
    if {[regexp {^(\d+)\.\d+\.\d+\.\d+$} $a -> first] && $first >= 224} { return 1 }
    if {[string match -nocase ff* $a] && [string first : $a] >= 0} { return 1 }
    return 0
}
