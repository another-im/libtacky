# The Jingle SOCKS5 transport (XEP-0260 over XEP-0065): jinglefile.tcl's
# `socks5` and the mechanics under it (s5b.tcl). Two real clients -- juliet
# (c) and romeo (d) -- on mock conns, this file carrying every stanza one
# wrote for the other and playing both servers: their disco items, a
# XEP-0065 proxy on each domain (the JIDs are proxy.capulet.lit and
# proxy.montague.lit, the streamhost one SOCKS5 relay played here on the
# loopback), its activation. The sockets are real: the listener of a direct
# candidate, the dials, the relay, the bytes.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mockrtc
package require sha1

namespace eval ::s5t {
    variable JBARE juliet@capulet.lit
    variable JFULL juliet@capulet.lit/balcony
    variable RBARE romeo@montague.lit
    variable RFULL romeo@montague.lit/garden
    variable NS_FT  urn:xmpp:jingle:apps:file-transfer:5
    variable NS_DC  urn:xmpp:jingle:transports:webrtc-datachannel:1
    variable NS_IBB urn:xmpp:jingle:transports:ibb:1
    variable NS_S5B urn:xmpp:jingle:transports:s5b:1
    variable NS_BS  http://jabber.org/protocol/bytestreams
    variable NS_JINGLE urn:xmpp:jingle:1
    variable Wire   ;# who -> stanzas it wrote for the other, in order
    variable Dirs
    # Whether the servers list a proxy, and the relay's port.
    variable ProxyOn 0
    variable RelayPort 0
    # The host a domain's streamhost names, %d its domain.
    variable StreamhostHost 127.0.0.1
    # A host every s5b candidate carried between the two is rewritten to,
    # "" none.
    variable CandHost ""
}

set ::s5t::root [file join [temporaryDirectory] s5t]
foreach who {c d} {
    set ::s5t::Dirs($who) [list [file join $::s5t::root $who data] [file join $::s5t::root $who cache]]
}
set ::s5t::FEATS [list $::s5t::NS_FT $::s5t::NS_S5B $::s5t::NS_IBB]

set ::s5t::common [tacky_env -mock conn -capture-emit 1 \
    -backend-client [list -host capulet.lit -port 5222 -username juliet -password pass \
        -resource balcony -owner ::tacky \
        -data-dir [lindex $::s5t::Dirs(c) 0] -cache-dir [lindex $::s5t::Dirs(c) 1]] \
    -extra-setup {
        set ::tacky_tap_offers 1
        catch {tacky setting set -key ice_relay_only -value ""}
        file delete -force -- $::s5t::root
        foreach who {c d} { foreach dir $::s5t::Dirs($who) { file mkdir $dir } }
        tacky_client d -host montague.lit -port 5222 -username romeo -password pass \
            -resource garden -owner ::tacky \
            -data-dir [lindex $::s5t::Dirs(d) 0] -cache-dir [lindex $::s5t::Dirs(d) 1]
        foreach {cl full} [list c $::s5t::JFULL d $::s5t::RFULL] {
            $cl conn configure -bound-jid $full
            $cl conn fire_ready 0
            $cl conn clear
        }
        array unset ::s5t::Wire
        array set ::s5t::Wire {c {} d {}}
        mockrtc::reset
        catch {tacky setting set -key file_transfer_p2p -value 1}
        catch {tacky setting set -key file_transfer_ports -value ""}
        set ::tacky_s5b::LocalAddressesForTest {* 127.0.0.1}
        set ::s5t::ProxyOn 0
        set ::s5t::StreamhostHost 127.0.0.1
        set ::s5t::CandHost ""
        set ::s5t::Activations {}
        ::s5t::relay_start
        c omemo set_enabled -jid $::s5t::RBARE -value 0
        d omemo set_enabled -jid $::s5t::JBARE -value 0
    } -extra-cleanup {
        catch {d destroy}
        ::s5t::relay_stop
        set ::tacky_s5b::LocalAddressesForTest {}
        file delete -force -- $::s5t::root
    }]

mockrtc::install

# ---- the relay: a XEP-0065 proxy's streamhost ------------------------------
#
# Each connection is answered as a streamhost answers it (no
# authentication, CONNECT with the hash, success) and parked under its
# DST.ADDR; an activation that names a hash with two connections parked
# copies each into the other.

proc ::s5t::relay_start {} {
    variable RelayPort
    variable Parked
    array unset Parked
    array set Parked {}
    set ::s5t::RelayLog {}
    set ::s5t::relay [socket -server ::s5t::relay_accept -myaddr 127.0.0.1 0]
    set RelayPort [lindex [fconfigure $::s5t::relay -sockname] 2]
}

proc ::s5t::relay_stop {} {
    variable Parked
    catch {close $::s5t::relay}
    foreach k [array names Parked] { foreach ch $Parked($k) { catch {close $ch} } }
    array unset Parked
}

proc ::s5t::relay_accept {chan addr port} {
    fconfigure $chan -blocking 0 -translation binary -buffering none
    set ::s5t::RelayBuf($chan) ""
    set ::s5t::RelayState($chan) greet
    fileevent $chan readable [list ::s5t::relay_read $chan]
}

proc ::s5t::relay_read {chan} {
    variable Parked
    if {[catch {read $chan} data] || ($data eq "" && [eof $chan])} {
        catch {close $chan}
        return
    }
    append ::s5t::RelayBuf($chan) $data
    set buf $::s5t::RelayBuf($chan)
    if {$::s5t::RelayState($chan) eq "greet"} {
        if {[string length $buf] < 3} return
        puts -nonewline $chan [binary format cc 5 0]
        set ::s5t::RelayBuf($chan) [string range $buf 3 end]
        set buf $::s5t::RelayBuf($chan)
        set ::s5t::RelayState($chan) request
    }
    if {[string length $buf] < 47} return
    set dst [string range $buf 5 44]
    puts -nonewline $chan [binary format ccccc 5 0 0 3 40]$dst[binary format S 0]
    fileevent $chan readable {}
    lappend Parked($dst) $chan
    lappend ::s5t::RelayLog $dst
}

# The activation the proxy JID $proxy got from $from: ok when its two ends
# are parked.
proc ::s5t::relay_activate {from sid target} {
    variable Parked
    set dst [string tolower [::sha1::sha1 -hex "$sid$from$target"]]
    lappend ::s5t::Activations [list $from $sid $target]
    if {![info exists Parked($dst)] || [llength $Parked($dst)] != 2} { return 0 }
    lassign $Parked($dst) a b
    unset Parked($dst)
    fcopy $a $b -command [list ::s5t::relay_done $a $b]
    fcopy $b $a -command [list ::s5t::relay_done $b $a]
    return 1
}

proc ::s5t::relay_done {from to args} {
    catch {close $from}
    catch {close $to}
}

# ---- the two servers ------------------------------------------------------

proc ::s5t::pump {{rounds 20}} {
    variable Wire
    set moved 1
    for {set i 0} {$i < $rounds && $moved} {incr i} {
        update
        set moved 0
        foreach {src dst dstBare} [list c d $::s5t::RBARE d c $::s5t::JBARE] {
            set stanzas [$src conn get_written]
            $src conn clear
            foreach s $stanzas {
                if {[dict get $s tag] ni {iq message}} continue
                set to ""
                if {[dict exists $s attrs to]} { set to [dict get $s attrs to] }
                if {$to eq "" || [string first @ $to] < 0} {
                    if {[::s5t::answer_server $src $s]} { set moved 1 }
                    continue
                }
                if {[jid bare $to] ne $dstBare} continue
                dict set s attrs from [$src cget -jid]
                if {$::s5t::CandHost ne ""} { set s [::s5t::rehost $s $::s5t::CandHost] }
                lappend Wire($src) $s
                $dst conn feed $s
                set moved 1
            }
        }
        update
        tacky_tap_offers c
        tacky_tap_offers d
    }
}

# $node with the host of every s5b candidate in it made $host.
proc ::s5t::rehost {node host} {
    if {[dict get $node tag] eq "candidate" && [dict exists $node attrs host]} {
        dict set node attrs host $host
    }
    if {[dict exists $node children]} {
        dict set node children [lmap k [dict get $node children] { ::s5t::rehost $k $host }]
    }
    return $node
}

# What a server answers: extdisco (nothing), the domain's items (its proxy
# when ProxyOn), the proxy's disco#info and streamhost, the activation.
proc ::s5t::answer_server {src st} {
    if {[dict get $st tag] ne "iq"} { return 0 }
    if {![llength [dict get $st children]]} { return 0 }
    set child [lindex [dict get $st children] 0]
    set full [$src cget -jid]
    jid explode $full e
    set domain $e(domain)
    set to [xsearch $st -get @to]
    set id [xsearch $st -get @id]
    set ns [dict get $child ns]
    set from [expr {$to eq "" ? $domain : $to}]
    set payload ""
    set error ""
    switch -- [dict get $child tag]/$ns {
        services/urn:xmpp:extdisco:2 {
            set payload [j services -ns urn:xmpp:extdisco:2]
        }
        query/http://jabber.org/protocol/disco#items {
            if {$to ne $domain} { return 0 }
            set payload [j query -ns http://jabber.org/protocol/disco#items {
                j item -jid conference.$domain
                if {$::s5t::ProxyOn ne "0"} { j item -jid proxy.$domain }
            }]
        }
        query/http://jabber.org/protocol/disco#info {
            if {$to eq "proxy.$domain"} {
                set payload [j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category proxy -type bytestreams -name Proxy
                    j feature -var http://jabber.org/protocol/bytestreams
                }]
            } elseif {$to eq "conference.$domain"} {
                set payload [j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category conference -type text
                }]
            } else {
                return 0
            }
        }
        query/http://jabber.org/protocol/bytestreams {
            if {[jid bare $to] ne "proxy.$domain"} { return 0 }
            if {[xsearch $st -get @type] eq "get"} {
                set payload [j query -ns $::s5t::NS_BS {
                    j streamhost -ns $::s5t::NS_BS -jid [expr {$::s5t::ProxyOn eq "foreign" ? "proxy.elsewhere.lit" : "proxy.$domain/7"}] -host [string map [list %d $domain] $::s5t::StreamhostHost] -port $::s5t::RelayPort
                }]
            } else {
                set sid [xsearch $child -get @sid]
                set target [xsearch $child activate -get body]
                if {![::s5t::relay_activate $full $sid $target]} { set error item-not-found }
            }
        }
        default { return 0 }
    }
    if {$error ne ""} {
        $src conn feed [j iq -type error -from $from -to $full -id $id {
            j error -type cancel { j $error -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
    } else {
        $src conn feed [j iq -type result -from $from -to $full -id $id {
            if {$payload ne ""} { j #as-is $payload }
        }]
    }
    return 1
}

# Pump until $cond holds, letting the sockets' events in between; 1 if it
# did within $ms.
proc ::s5t::until {cond {ms 10000}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $deadline} {
        ::s5t::pump 3
        if {[uplevel 1 [list expr $cond]]} { return 1 }
        after 5 [list set ::s5t::tick 1]
        vwait ::s5t::tick
    }
    return [uplevel 1 [list expr $cond]]
}

proc ::s5t::settle {{ms 300}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $deadline} {
        ::s5t::pump 3
        after 5 [list set ::s5t::tick 1]
        vwait ::s5t::tick
    }
}

# ---- caps, files, what was said ---------------------------------------------

proc ::s5t::give_caps {who peerFull features} {
    set queryNode [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name Other
        foreach f $features { j feature -var $f }
    }]
    set ver [$who caps HashDiscoQuery $queryNode]
    $who conn feed [j presence -from $peerFull {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 \
            -node http://other.example -ver $ver
    }]
    foreach s [$who conn get_written] {
        if {[dict get $s tag] eq "iq"
                && [llength [xsearch $s query -ns http://jabber.org/protocol/disco#info]] > 0
                && [xsearch $s -get @to] eq $peerFull} {
            $who conn feed [j iq -type result -from $peerFull -to [$who cget -jid] \
                -id [xsearch $s -get @id] { j #as-is $queryNode }]
        }
    }
    $who conn clear
}

proc ::s5t::contacts {} {
    c roster StoreItem [j item -jid $::s5t::RBARE -subscription both]
    d roster StoreItem [j item -jid $::s5t::JBARE -subscription both]
}

proc ::s5t::write_file {name n} {
    set l {}
    for {set i 0} {$i < $n} {incr i} { lappend l [expr {($i * 7 + $i / 251) % 256}] }
    set path [file join $::s5t::root $name]
    set f [open $path wb]
    puts -nonewline $f [binary format c* $l]
    close $f
    return $path
}

proc ::s5t::read_file {path} {
    set f [open $path rb]
    set b [read $f]
    close $f
    return $b
}

proc ::s5t::updates {who} {
    set acc [jid bare [$who cget -jid]]
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Update>"} continue
        set args [lrange $e 2 end]
        if {[dict get $args -acc] ne $acc} continue
        lappend out [dict remove $args -acc]
    }
    return $out
}
proc ::s5t::last_update {who} { return [lindex [::s5t::updates $who] end] }
proc ::s5t::sids {who} { return [dict keys [$who jinglefile sessions]] }
proc ::s5t::session {who sid} { return [dict get [$who jinglefile sessions] $sid] }
proc ::s5t::rows {who chat} { return [$who message messagestore rows $chat] }

proc ::s5t::jingles {who action} {
    set out {}
    foreach s $::s5t::Wire($who) {
        set jg [xsearch $s jingle -ns $::s5t::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq $action} { lappend out $jg }
    }
    return $out
}

# The SOCKS5 reports $who sent, in order: candidate-used/CID,
# candidate-error, activated/CID, proxy-error.
proc ::s5t::reports {who} {
    set out {}
    foreach jg [::s5t::jingles $who transport-info] {
        set t [xsearch $jg content transport -ns $::s5t::NS_S5B -get node]
        if {$t eq ""} continue
        foreach k [dict get $t children] {
            set tag [dict get $k tag]
            set cid [xsearch $k -get @cid]
            lappend out [expr {$cid eq "" ? $tag : "$tag/$cid"}]
        }
    }
    return $out
}

# The candidates of $who's transport in its jingle $jg: {cid type host port priority jid}.
proc ::s5t::cands {jg} {
    set t [xsearch $jg content transport -ns $::s5t::NS_S5B -get node]
    lmap c [xsearch $t candidate] {
        xsearch $c -get {@cid @type @host @port @priority @jid}
    }
}

# Both ends done; the received file the same bytes as $path.
proc ::s5t::delivered {path} {
    set drow [lindex [::s5t::rows d $::s5t::JBARE] 0]
    set datt [lindex [dict get $drow attachments] 0]
    if {[dict get $datt url] eq ""} { return 0 }
    expr {[d file read -url [dict get $datt url]] eq [::s5t::read_file $path]}
}

proc ::s5t::both_idle {} {
    expr {[llength [::s5t::sids c]] == 0 && [llength [::s5t::sids d]] == 0}
}

proc ::s5t::ends {} {
    set cu [::s5t::last_update c]
    set du [::s5t::last_update d]
    list [dict get $cu -transport]/[dict get $cu -state] [dict get $du -transport]/[dict get $du -state]
}

# $n bytes from the non-blocking $chan, the event loop running meanwhile
# (the far end is in this interpreter).
proc ::s5t::read_n {chan n} {
    set out ""
    set deadline [expr {[clock milliseconds] + 5000}]
    while {[string length $out] < $n && [clock milliseconds] < $deadline} {
        append out [read $chan [expr {$n - [string length $out]}]]
        if {[string length $out] >= $n || [eof $chan]} break
        after 5 [list set ::s5t::tick 1]
        vwait ::s5t::tick
    }
    return $out
}

# ---- the features and the order --------------------------------------------

test s5b-feature-advertised {the client advertises the Jingle SOCKS5 transport, and not XEP-0065's own bytestreams} \
    {*}$::s5t::common -body {
    set feats [xsearch [c caps BuildQueryNode] feature -gather @var]
    list [expr {$::s5t::NS_S5B in $feats}] [expr {$::s5t::NS_BS in $feats}]
} -result {1 0}

test s5b-transport-order {the data channel, then SOCKS5, then IBB; the account's order rules, and only names this build has are taken} \
    {*}$::s5t::common -body {
    ::s5t::give_caps c $::s5t::RFULL [list $::s5t::NS_FT $::s5t::NS_DC $::s5t::NS_S5B $::s5t::NS_IBB]
    set default [c jinglefile Transports $::s5t::RFULL 1000]
    set listed [c jinglefile transports]
    c jinglefile set_transports -transports {socks5 ibb}
    set mine [c jinglefile Transports $::s5t::RFULL 1000]
    set bad [list [catch {c jinglefile set_transports -transports {ice-udp}} e1] $e1 \
        [catch {c jinglefile set_transports -transports {ibb ibb}} e2] $e2]
    set kept [c jinglefile transports]
    c jinglefile set_transports -transports {}
    list $default $listed $mine $bad $kept [c jinglefile transports]
} -result {{datachannel socks5 ibb} {datachannel socks5 ibb} {socks5 ibb} {1 {set_transports: ice-udp is not a transport of this build (datachannel, socks5, ibb)} 1 {set_transports: ibb named twice}} {socks5 ibb} {datachannel socks5 ibb}}

test s5b-proxies-are-discovered {proxies walks the domain's items for proxy/bytestreams and asks each its streamhost; proxy is set_proxy's or the first} \
    {*}$::s5t::common -body {
    set ::s5t::ProxyOn 1
    set ::s5t::got {}
    c jinglefile proxies -command {apply {{l} { set ::s5t::got $l }}}
    ::s5t::until {$::s5t::got ne ""}
    set ::s5t::p ""
    c jinglefile proxy -command {apply {{p} { set ::s5t::p $p }}}
    ::s5t::until {$::s5t::p ne ""}
    set first $::s5t::p
    c jinglefile set_proxy -jid nowhere.capulet.lit
    set ::s5t::p ""
    c jinglefile proxy -command {apply {{p} { set ::s5t::p $p }}}
    update
    list [expr {$::s5t::got eq [list [list jid proxy.capulet.lit/7 host 127.0.0.1 port $::s5t::RelayPort]]}] \
        $first $::s5t::p \
        [catch {c jinglefile set_proxy -jid "not a jid@@"}] \
        [c jinglefile set_proxy -jid ""]
} -result {1 proxy.capulet.lit/7 proxy.capulet.lit/7 1 {}}

test s5b-no-proxy-listed {a server that lists no proxy answers an empty list, and proxy ''} \
    {*}$::s5t::common -body {
    set ::s5t::got none
    c jinglefile proxies -command {apply {{l} { set ::s5t::got $l }}}
    ::s5t::until {$::s5t::got ne "none"}
    set ::s5t::p none
    c jinglefile proxy -command {apply {{p} { set ::s5t::p $p }}}
    update
    list $::s5t::got $::s5t::p
} -result {{} {}}

test s5b-streamhost-of-another-jid-is-not-taken {a streamhost naming a JID other than the proxy's own (ejabberd's resource aside) is not a proxy we use} \
    {*}$::s5t::common -body {
    set ::s5t::ProxyOn foreign
    set ::s5t::got none
    c jinglefile proxies -command {apply {{l} { set ::s5t::got $l }}}
    ::s5t::until {$::s5t::got ne "none"}
    set ::s5t::got
} -result {}

test s5b-set-proxy-picks-by-the-service {set_proxy naming the proxy's service JID picks it when its streamhost carries a resource} \
    {*}$::s5t::common -body {
    set ::s5t::ProxyOn 1
    c jinglefile set_proxy -jid proxy.capulet.lit
    c jinglefile PickProxy [list {jid other.capulet.lit host h port 1} {jid proxy.capulet.lit/7 host 127.0.0.1 port 2}]
} -result {jid proxy.capulet.lit/7 host 127.0.0.1 port 2}

test s5b-dstaddr-is-the-xeps {the hash is SHA1(SID + requester + target), lower-case hex (XEP-0065 §5.3.2)} -body {
    ::tacky_s5b::dstaddr vj3hs98y requester@example.com/foo target@example.org/bar
} -result [string tolower [::sha1::sha1 -hex vj3hs98yrequester@example.com/footarget@example.org/bar]]

# ---- direct candidates -------------------------------------------------------

test s5b-initiate-shape {an offer to a SOCKS5 peer carries the s5b transport: sid, our DST.ADDR, tcp, a direct candidate on our listener} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file doc.pdf 3000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::until {[llength [::s5t::jingles c session-initiate]] > 0}
    set jg [lindex [::s5t::jingles c session-initiate] 0]
    set t [xsearch $jg content transport -ns $::s5t::NS_S5B -get node]
    set ssid [xsearch $t -get @sid]
    lassign [lindex [::s5t::cands $jg] 0] cid type host port prio cj
    # Something listens there, and refuses a stranger's hash.
    set probe [socket 127.0.0.1 $port]
    fconfigure $probe -translation binary -buffering none -blocking 0
    puts -nonewline $probe [binary format ccc 5 1 0]
    set greet [::s5t::read_n $probe 2]
    puts -nonewline $probe [binary format ccccc 5 1 0 3 40][string repeat a 40][binary format S 0]
    binary scan [::s5t::read_n $probe 2] cucu ver rep
    close $probe
    list [expr {$ssid ne "" && $ssid ne [xsearch $jg -get @sid]}] \
        [expr {[xsearch $t -get @dstaddr] eq [::tacky_s5b::dstaddr $ssid $::s5t::JFULL $::s5t::RFULL]}] \
        [xsearch $t -get @mode] [llength [::s5t::cands $jg]] $type $host $prio $cj \
        [binary encode hex $greet] $rep \
        [dict get [::s5t::last_update c] -transport]
} -result [list 1 1 tcp 1 direct 127.0.0.1 [expr {(126 << 16) + 65535}] juliet@capulet.lit/balcony 0500 5 socks5]

test s5b-direct-end-to-end {a file crosses a direct SOCKS5 stream: both sides report, the initiator's choice wins the tie, the rows have it} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 300000]
    set ::s5t::readies {}
    mock_trace add ::tacky_jinglefile_socks5 S5bReady enter {apply {{cmd op} {
        lappend ::s5t::readies [lindex $cmd 4]
    }}}
    try {
        c message send_file -chat $::s5t::RBARE -path $path
        ::s5t::until {[::s5t::both_idle]} 20000
    } finally {
        mock_trace remove ::tacky_jinglefile_socks5 S5bReady enter {apply {{cmd op} {
            lappend ::s5t::readies [lindex $cmd 4]
        }}}
    }
    set init [lindex [::s5t::jingles c session-initiate] 0]
    set acc [lindex [::s5t::jingles d session-accept] 0]
    set ccid [lindex [lindex [::s5t::cands $init] 0] 0]
    set dcid [lindex [lindex [::s5t::cands $acc] 0] 0]
    set dt [xsearch $acc content transport -ns $::s5t::NS_S5B -get node]
    set ssid [xsearch $dt -get @sid]
    list [::s5t::reports c] [::s5t::reports d] \
        [list $ccid $dcid] \
        [expr {[xsearch $dt -get @dstaddr] eq [::tacky_s5b::dstaddr $ssid $::s5t::RFULL $::s5t::JFULL]}] \
        [xsearch $dt -get @mode] \
        [llength $::s5t::readies] [::s5t::delivered $path] [::s5t::ends]
} -match glob -result {candidate-used/* candidate-used/* * 1 {} 2 1 {socks5/done socks5/done}}

test s5b-a-file-asked-again-crosses {a declined file asked for again (senders=responder) crosses SOCKS5: the asker offers its candidates, the device that holds the file answers with its own and sends} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    ::s5t::give_caps d $::s5t::JFULL $::s5t::FEATS
    set path [::s5t::write_file notes.txt 50000]
    set ::tacky_tap_offers 0
    try {
        c message send_file -chat $::s5t::RBARE -path $path
        ::s5t::until {[llength [::s5t::updates d]] && [dict get [::s5t::last_update d] -state] eq "offered"}
        set offered [::s5t::last_update d]
        d file decline -id [dict get $offered -id]
        ::s5t::until {[::s5t::both_idle]}
    } finally { set ::tacky_tap_offers 1 }
    set ts [dict get $offered -message]
    set id [d file request_direct -chat $::s5t::JBARE -id [row_id_of d $::s5t::JBARE $ts]]
    ::s5t::until {[::s5t::both_idle]} 20000
    set init [lindex [::s5t::jingles d session-initiate] 0]
    set acc [lindex [::s5t::jingles c session-accept] 0]
    set du [::s5t::last_update d]
    list [xsearch $init content -get @senders] [llength [::s5t::cands $init]] [llength [::s5t::cands $acc]] \
        [expr {[dict get $du -id] == $id}] [::s5t::delivered $path] [::s5t::ends]
} -result {responder 1 1 1 1 {socks5/done socks5/done}}

test s5b-writes-at-most-4-kib-and-ends-the-stream {the sender's channel hands the socket at most 4096 bytes a write, and once the last byte is on the wire its write side is shut, the receiver done before its word comes back (Prosody's mod_proxy65 kept a relayed stream's last bytes until a side closed: interop #29 wave 3, 0065-1)} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 100000]
    set ::s5t::sizes {}
    set ::s5t::shut {}
    set pump {apply {{cmd op} {
        lappend ::s5t::sizes [fconfigure [lindex $cmd 6] -buffersize]
    }}}
    set half {apply {{cmd op} {
        lappend ::s5t::shut [lindex $cmd 5]
    }}}
    mock_trace add ::tacky_jinglefile_socks5 S5bPump enter $pump
    mock_trace add ::tacky_jinglefile_socks5 S5bHalfClose enter $half
    try {
        c message send_file -chat $::s5t::RBARE -path $path
        ::s5t::until {[::s5t::both_idle]} 20000
    } finally {
        mock_trace remove ::tacky_jinglefile_socks5 S5bPump enter $pump
        mock_trace remove ::tacky_jinglefile_socks5 S5bHalfClose enter $half
    }
    list [lsort -unique $::s5t::sizes] [expr {[llength $::s5t::shut] >= 1}] \
        [::s5t::delivered $path] [::s5t::ends]
} -result {4096 1 1 {socks5/done socks5/done}}

test s5b-both-report-the-others-candidate {each side reports the candidate the other offered} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 5000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::until {[::s5t::both_idle]}
    set ccid [lindex [lindex [::s5t::cands [lindex [::s5t::jingles c session-initiate] 0]] 0] 0]
    set dcid [lindex [lindex [::s5t::cands [lindex [::s5t::jingles d session-accept] 0]] 0] 0]
    list [expr {[::s5t::reports c] eq "candidate-used/$dcid"}] \
        [expr {[::s5t::reports d] eq "candidate-used/$ccid"}] [::s5t::delivered $path]
} -result {1 1 1}

test s5b-cids-that-read-as-numbers {candidate ids that expr would read as numbers (digits around an e) are reported and matched as they are: the file crosses SOCKS5} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 5000]
    mock_rename ::tacky_jinglefile_socks5 S5bCid S5bCid.real
    mock_proc ::tacky_jinglefile_socks5 S5bCid {} {
        format 6055e%07d [incr ::s5t::cidSeq]
    }
    try {
        c message send_file -chat $::s5t::RBARE -path $path
        ::s5t::until {[::s5t::both_idle]}
    } finally {
        mock_rename ::tacky_jinglefile_socks5 S5bCid {}
        mock_rename ::tacky_jinglefile_socks5 S5bCid.real S5bCid
    }
    list [::s5t::delivered $path] [::s5t::ends]
} -result {1 {socks5/done socks5/done}}

test s5b-listener-closes-with-the-session {the listener is there while a session wants it and gone after} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 5000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::until {[llength [::s5t::jingles c session-initiate]] > 0}
    set port [lindex [lindex [::s5t::cands [lindex [::s5t::jingles c session-initiate] 0]] 0] 3]
    ::s5t::until {[::s5t::both_idle]}
    list [catch {close [socket 127.0.0.1 $port]}] [::s5t::delivered $path]
} -result {1 1}

test s5b-port-range {a listener takes a port of the setting file_transfer_ports} \
    {*}$::s5t::common -body {
    # A free port, and the next.
    set probe [socket -server {apply {{args} {}}} -myaddr 127.0.0.1 0]
    set free [lindex [fconfigure $probe -sockname] 2]
    close $probe
    tacky setting set -key file_transfer_ports -value "$free-[expr {$free + 3}]"
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 5000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::until {[llength [::s5t::jingles c session-initiate]] > 0}
    set port [lindex [lindex [::s5t::cands [lindex [::s5t::jingles c session-initiate] 0]] 0] 3]
    ::s5t::until {[::s5t::both_idle]}
    list [expr {$port >= $free && $port <= $free + 3}] [::s5t::delivered $path]
} -result {1 1}

test s5b-p2p-off-offers-no-direct-candidate {with file_transfer_p2p "0" no listener is opened: neither the offer nor the accept names a direct candidate} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 5000]
    # The setting is the installation's, both clients' here; the send is
    # made by hand, as message.tcl would not make it with the switch off.
    tacky setting set -key file_transfer_p2p -value 0
    c jinglefile send -id 31 -chat $::s5t::RBARE -to $::s5t::RFULL -path $path -encrypt 0
    ::s5t::until {[::s5t::both_idle]}
    list [llength [::s5t::cands [lindex [::s5t::jingles c session-initiate] 0]]] \
        [llength [::s5t::cands [lindex [::s5t::jingles d session-accept] 0]]] \
        [::s5t::delivered $path] [::s5t::ends]
} -result {0 0 1 {ibb/done ibb/done}}

# ---- the proxy ---------------------------------------------------------------

test s5b-through-the-servers-proxy {with no direct candidate, both sides use the other's proxy; the tie goes to the initiator's, which the responder activates} \
    {*}$::s5t::common -body {
    # The servers' proxy is on the loopback, beside us: our route to the
    # server is too, but nothing direct is offered (the switch off).
    tacky setting set -key file_transfer_p2p -value 0
    set ::s5t::ProxyOn 1
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 200000]
    c jinglefile send -id 41 -chat $::s5t::RBARE -to $::s5t::RFULL -path $path -encrypt 0
    ::s5t::until {[::s5t::both_idle]} 20000
    set init [lindex [::s5t::jingles c session-initiate] 0]
    set acc [lindex [::s5t::jingles d session-accept] 0]
    lassign [lindex [::s5t::cands $init] 0] ccid ctype chost cport cprio cjid
    lassign [lindex [::s5t::cands $acc] 0] dcid dtype dhost dport dprio djid
    set ssid [xsearch $init content transport -ns $::s5t::NS_S5B -get @sid]
    list $ctype [jid bare $cjid] $dtype [jid bare $djid] [expr {$cprio == (10 << 16) + 65535}] \
        [expr {[::s5t::reports c] eq "candidate-used/$dcid"}] \
        [expr {[::s5t::reports d] eq "candidate-used/$ccid activated/$dcid"}] \
        [expr {$::s5t::Activations eq [list [list $::s5t::RFULL $ssid $::s5t::JFULL]]}] \
        [::s5t::delivered $path] [::s5t::ends]
} -result {proxy proxy.capulet.lit proxy proxy.montague.lit 1 1 1 1 1 {socks5/done socks5/done}}

# A relay that hands each side's bytes on $size at a time, waiting
# $gap ms between two (the activation's copy, in place of fcopy's), as a
# proxy that reads and relays in pieces does: Prosody's mod_proxy65 reads
# 4096 bytes a time from either end. The receiver must take the stream
# over any number of reads, past its channel's 4096-byte buffer.
proc ::s5t::chunked_relay {size gap} {
    set ::s5t::ChunkSize $size
    set ::s5t::ChunkGap $gap
    set ::s5t::ChunkWrites {}
    rename ::s5t::relay_activate ::s5t::relay_activate.real
    proc ::s5t::relay_activate {from sid target} {
        variable Parked
        set dst [string tolower [::sha1::sha1 -hex "$sid$from$target"]]
        lappend ::s5t::Activations [list $from $sid $target]
        if {![info exists Parked($dst)] || [llength $Parked($dst)] != 2} { return 0 }
        lassign $Parked($dst) a b
        unset Parked($dst)
        fileevent $a readable [list ::s5t::chunk_move $a $b]
        fileevent $b readable [list ::s5t::chunk_move $b $a]
        return 1
    }
}

proc ::s5t::chunked_relay_off {} {
    rename ::s5t::relay_activate {}
    rename ::s5t::relay_activate.real ::s5t::relay_activate
}

proc ::s5t::chunk_move {from to} {
    if {[catch {read $from $::s5t::ChunkSize} data] || ($data eq "" && [eof $from])} {
        ::s5t::relay_done $from $to
        return
    }
    if {$data eq ""} return
    if {[catch {puts -nonewline $to $data; flush $to}]} {
        ::s5t::relay_done $from $to
        return
    }
    lappend ::s5t::ChunkWrites [string length $data]
    fileevent $from readable {}
    after $::s5t::ChunkGap [list ::s5t::chunk_resume $from $to]
}

proc ::s5t::chunk_resume {from to} {
    if {[catch {fileevent $from readable [list ::s5t::chunk_move $from $to]}]} return
}

foreach {size gap} {4096 40 7000 40 1000 5} {
    test s5b-mediated-receive-in-pieces-of-$size "a file received through a proxy that relays it $size bytes a write, with a pause between two, is whole and done (interop#88 bug 8)" \
        {*}$::s5t::common -body {
        # Only the proxies: the stream is the relay's, as through
        # Prosody's mod_proxy65.
        tacky setting set -key file_transfer_p2p -value 0
        set ::s5t::ProxyOn 1
        ::s5t::chunked_relay $size $gap
        try {
            ::s5t::contacts
            ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
            set path [::s5t::write_file pic.png 20000]
            c jinglefile send -id 41 -chat $::s5t::RBARE -to $::s5t::RFULL -path $path -encrypt 0
            ::s5t::until {[::s5t::both_idle]} 20000
        } finally {
            ::s5t::chunked_relay_off
        }
        set biggest 0
        foreach n $::s5t::ChunkWrites { if {$n > $biggest} { set biggest $n } }
        list [expr {[llength $::s5t::ChunkWrites] >= 20000 / $size}] [expr {$biggest <= $size}] \
            [llength $::s5t::Activations] [::s5t::delivered $path] [::s5t::ends]
    } -result {1 1 1 1 {socks5/done socks5/done}}
}

# Since 1.2.18 an accepted offer is `active` from the accept on (the
# tap in the suite's helpers is the user's accept): the receiver's updates
# go offered, then active from loaded 0, then done, over SOCKS5 direct and
# under ice_relay_only alike.
proc ::s5t::receiver_states {} {
    set out {}
    foreach u [::s5t::updates d] {
        set st [dict get $u -state]
        if {[lindex $out end] ne $st} { lappend out $st }
    }
    set first [lsearch -inline -index 1 -exact [lmap u [::s5t::updates d] {
        list [dict get $u -loaded] [dict get $u -state]}] active]
    return [list $out [lindex $first 0]]
}

test s5b-accepted-offer-is-active {over a direct SOCKS5 stream the receiver's transfer goes offered, active from loaded 0, done} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 300000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::until {[::s5t::both_idle]} 20000
    list {*}[::s5t::receiver_states] [::s5t::ends]
} -result {{offered active done} 0 {socks5/done socks5/done}}

test s5b-relay-only-accepted-offer-is-active {under ice_relay_only the receiver's transfer goes offered, active from loaded 0, done} \
    {*}$::s5t::common -body {
    tacky setting set -key ice_relay_only -value 1
    set ::s5t::ProxyOn 1
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 20000]
    c jinglefile send -id 51 -chat $::s5t::RBARE -to $::s5t::RFULL -path $path -encrypt 0
    ::s5t::until {[::s5t::both_idle]} 20000
    list {*}[::s5t::receiver_states] [::s5t::ends]
} -result {{offered active done} 0 {ibb/done ibb/done}}

test s5b-direct-beats-a-proxy {a direct candidate outranks a proxy one, so nothing is activated} \
    {*}$::s5t::common -body {
    set ::s5t::ProxyOn 1
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 20000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::until {[::s5t::both_idle]}
    set init [lindex [::s5t::jingles c session-initiate] 0]
    list [lmap c [::s5t::cands $init] { lindex $c 1 }] $::s5t::Activations [::s5t::delivered $path]
} -result {{direct proxy} {} 1}

test s5b-proxy-error-falls-to-ibb {a proxy whose activation fails is a proxy-error, and the initiator moves the file to IBB} \
    {*}$::s5t::common -body {
    # The servers' proxy is on the loopback, beside us: our route to the
    # server is too, but nothing direct is offered (the switch off).
    tacky setting set -key file_transfer_p2p -value 0
    set ::s5t::ProxyOn 1
    rename ::s5t::relay_activate ::s5t::relay_activate.real
    proc ::s5t::relay_activate {from sid target} {
        lappend ::s5t::Activations [list $from $sid $target]
        return 0
    }
    try {
        ::s5t::contacts
        ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
        set path [::s5t::write_file pic.png 20000]
        c jinglefile send -id 41 -chat $::s5t::RBARE -to $::s5t::RFULL -path $path -encrypt 0
        ::s5t::until {[::s5t::both_idle]}
    } finally {
        rename ::s5t::relay_activate {}
        rename ::s5t::relay_activate.real ::s5t::relay_activate
    }
    set replace [lindex [::s5t::jingles c transport-replace] 0]
    list [lindex [::s5t::reports d] end] \
        [llength [xsearch $replace content transport -ns $::s5t::NS_IBB]] \
        [::s5t::delivered $path] [::s5t::ends]
} -result {proxy-error 1 1 {ibb/done ibb/done}}

# ---- failure and the fallbacks -------------------------------------------------

test s5b-no-candidate-either-way-falls-to-ibb {with nothing to connect to, both report candidate-error and the initiator replaces the transport with IBB} \
    {*}$::s5t::common -body {
    set ::tacky_s5b::LocalAddressesForTest {* {}}
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 20000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::until {[::s5t::both_idle]}
    list [::s5t::reports c] [::s5t::reports d] \
        [llength [::s5t::jingles c transport-replace]] [llength [::s5t::jingles d transport-accept]] \
        [::s5t::delivered $path] [::s5t::ends]
} -result {candidate-error candidate-error 1 1 1 {ibb/done ibb/done}}

test s5b-no-candidate-and-no-ibb-uploads {a file too big for IBB whose SOCKS5 transport finds nothing falls back to the upload} \
    {*}$::s5t::common -body {
    set ::tacky_s5b::LocalAddressesForTest {* {}}
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file big.bin 1100000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::until {[llength [::s5t::sids c]] == 0}
    set crow [lindex [::s5t::rows c $::s5t::RBARE] 0]
    list [dict get $crow server_status] [llength [::s5t::jingles c transport-replace]] \
        [dict get [::s5t::last_update c] -transport]
} -result {uploading 0 http}

test s5b-unknown-candidate-used-is-an-error {a candidate-used naming a cid we never offered counts as candidate-error} \
    {*}$::s5t::common -body {
    set ::tacky_s5b::LocalAddressesForTest {* {}}
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 3000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::until {[llength [::s5t::jingles c session-initiate]] > 0}
    set sid [lindex [::s5t::sids c] 0]
    set ssid [dict get [::s5t::session c $sid] s5b_sid]
    c conn feed [j iq -type set -from $::s5t::RFULL -to $::s5t::JFULL -id x1 {
        j jingle -ns $::s5t::NS_JINGLE -action transport-info -sid $sid {
            j content -creator initiator -name file {
                j transport -ns $::s5t::NS_S5B -sid $ssid { j candidate-used -cid madeup }
            }
        }
    }]
    update
    dict get [::s5t::session c $sid] s5b_peer_used
} -result error

proc ::s5t::sdp {type} {
    set setup [expr {$type eq "offer" ? "actpass" : "active"}]
    return [join [list "v=0" "o=- 1 1 IN IP4 0.0.0.0" "s=-" "t=0 0" \
        "a=group:BUNDLE 0" \
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel" \
        "c=IN IP4 0.0.0.0" \
        "a=ice-ufrag:abcd" "a=ice-pwd:xyzxyzxyzxyzxyzxyzxyzx" "a=ice-options:trickle" \
        "a=fingerprint:sha-256 AA:BB:CC:DD" "a=setup:$setup" "a=mid:0" \
        "a=sctp-port:5000" "a=max-message-size:262144"] "\r\n"]\r\n
}

test s5b-data-channel-failure-moves-to-socks5 {a data channel that fails is replaced by SOCKS5 at once, never by a second data channel, and the file crosses it (interop#88 bug 14)} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL [list $::s5t::NS_FT $::s5t::NS_DC $::s5t::NS_S5B $::s5t::NS_IBB]
    set path [::s5t::write_file pic.png 30000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::pump
    set sid [lindex [::s5t::sids c] 0]
    set pc [dict get [::s5t::session c $sid] pc]
    mockrtc::fire $pc localDescription sdp [::s5t::sdp offer] sdpType offer
    ::s5t::pump
    mockrtc::fire $pc connectionState state failed
    ::s5t::until {[::s5t::both_idle]}
    # One pc on each side: none offered again.
    set replaces [::s5t::jingles c transport-replace]
    list [llength $replaces] \
        [llength [xsearch [lindex $replaces 0] content transport -ns $::s5t::NS_S5B]] \
        [llength [xsearch [lindex $replaces 0] content transport -ns $::s5t::NS_DC]] \
        pcs=[llength [mockrtc::calls create-peer]] \
        [llength [::s5t::jingles d transport-accept]] \
        [::s5t::delivered $path] [::s5t::ends]
} -result {1 1 0 pcs=2 1 1 {socks5/done socks5/done}}

# The peer answers our transport-replace to SOCKS5 with $how: `reject` a
# transport-reject, `error` an iq error; any other replace as it would.
proc ::s5t::refuse_s5b_replace {how} {
    set ::s5t::RefuseHow $how
    mock_rename ::tacky_jinglefile HandleTransportReplace HandleTransportReplace.real
    mock_proc ::tacky_jinglefile HandleTransportReplace {stanza jingle sid from} {
        if {[llength [xsearch $jingle content transport -ns urn:xmpp:jingle:transports:s5b:1]] == 0} {
            return [$self HandleTransportReplace.real $stanza $jingle $sid $from]
        }
        if {$::s5t::RefuseHow eq "error"} {
            $self IqError $stanza feature-not-implemented
            return
        }
        $self AckIq $stanza
        $self SendTransportVerdict $sid transport-reject ""
    }
}

proc ::s5t::refuse_s5b_replace_off {} {
    mock_rename ::tacky_jinglefile HandleTransportReplace {}
    mock_rename ::tacky_jinglefile HandleTransportReplace.real HandleTransportReplace
}

foreach {how what} {reject {a transport-reject} error {an iq error}} {
    test s5b-refused-socks5-replace-moves-to-ibb-$how "a peer refusing our replace of a failed data channel with SOCKS5 by $what gets IBB next, and the file crosses it (interop#88 bug 14)" \
        {*}$::s5t::common -body {
        ::s5t::contacts
        ::s5t::give_caps c $::s5t::RFULL [list $::s5t::NS_FT $::s5t::NS_DC $::s5t::NS_S5B $::s5t::NS_IBB]
        ::s5t::refuse_s5b_replace $how
        try {
            set path [::s5t::write_file pic.png 30000]
            c message send_file -chat $::s5t::RBARE -path $path
            ::s5t::pump
            set sid [lindex [::s5t::sids c] 0]
            set pc [dict get [::s5t::session c $sid] pc]
            mockrtc::fire $pc localDescription sdp [::s5t::sdp offer] sdpType offer
            ::s5t::pump
            mockrtc::fire $pc connectionState state failed
            ::s5t::until {[::s5t::both_idle]}
        } finally {
            ::s5t::refuse_s5b_replace_off
        }
        set kinds [lmap r [::s5t::jingles c transport-replace] {
            lindex [lmap ns [list $::s5t::NS_DC $::s5t::NS_S5B $::s5t::NS_IBB] w {dc s5b ibb} {
                if {[llength [xsearch $r content transport -ns $ns]] == 0} continue
                set w
            }] 0
        }]
        list $kinds [::s5t::delivered $path] [::s5t::ends]
    } -result {{s5b ibb} 1 {ibb/done ibb/done}}
}

test s5b-stream-broken-mid-file-moves-to-ibb {a SOCKS5 stream the receiver closes before the last byte is a transport that died: IBB takes over and the file is whole} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 200000]
    # Romeo's stream breaks after its first 1000 bytes: he takes those,
    # closes his end, and whatever else came over SOCKS5 is lost with it.
    # Juliet writes no more than her first chunk until then, so the break
    # finds her still writing (a loaded machine let the whole file reach
    # Romeo's first read, or her socket buffer, before the close: 19 of 240
    # runs finished over SOCKS5, and once the bytes after the cut were
    # dropped, a sender with nothing left to write never heard of it).
    mock_rename ::tacky_jinglefile OnBytes OnBytes.real
    mock_proc ::tacky_jinglefile OnBytes {sid bytes} {
        set s [dict get [$self sessions] $sid]
        if {[dict get $s transport] eq "socks5"} {
            if {[info exists ::s5t::cut]} return
            set ::s5t::cut 1
            set bytes [string range $bytes 0 999]
            after 0 [list close [dict get $s s5b_chan]]
            # Juliet writes on.
            foreach {chan script} $::s5t::held { fileevent $chan writable $script }
        }
        $self OnBytes.real $sid $bytes
    }
    set ::s5t::held {}
    mock_rename ::tacky_jinglefile_socks5 S5bPump S5bPump.real
    mock_proc ::tacky_jinglefile_socks5 S5bPump {sid chan} {
        if {![info exists ::s5t::cut] && [$sessions holds $sid]
                && [$sessions get $sid sent] > 0} {
            lappend ::s5t::held $chan [fileevent $chan writable]
            fileevent $chan writable {}
            return
        }
        $self S5bPump.real $sid $chan
    }
    unset -nocomplain ::s5t::cut
    try {
        c message send_file -chat $::s5t::RBARE -path $path
        ::s5t::until {[::s5t::both_idle]} 20000
    } finally {
        mock_rename ::tacky_jinglefile OnBytes {}
        mock_rename ::tacky_jinglefile OnBytes.real OnBytes
        mock_rename ::tacky_jinglefile_socks5 S5bPump {}
        mock_rename ::tacky_jinglefile_socks5 S5bPump.real S5bPump
    }
    list [info exists ::s5t::cut] [llength [::s5t::jingles c transport-replace]] \
        [::s5t::delivered $path] [::s5t::ends]
} -result {1 1 1 {ibb/done ibb/done}}

# ---- the rules -------------------------------------------------------------------

test s5b-offer-waiting-dials-nothing {an offer waiting for the user's accept (a stranger's) neither dials nor answers: the sender's listener sees nobody} \
    {*}$::s5t::common -body {
    # No roster and no tap: juliet's offer waits on romeo's side.
    set ::tacky_tap_offers 0
    c roster StoreItem [j item -jid $::s5t::RBARE -subscription both]
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 3000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::settle 500
    set sid [lindex [::s5t::sids c] 0]
    list [dict get [::s5t::session d $sid] state] [::s5t::reports d] \
        [dict get [::s5t::session c $sid] s5b_inbound] [llength [::s5t::jingles d session-accept]]
} -result {offered {} {} 0}

test s5b-proxied-responder-offers-and-dials-nothing-direct {a responder whose account goes through a proxy offers no direct candidate and dials none of the peer's: IBB carries the file} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    d configure -proxy {host 127.0.0.1 port 9 username {} password {}}
    set path [::s5t::write_file pic.png 20000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::until {[::s5t::both_idle]}
    set acc [lindex [::s5t::jingles d session-accept] 0]
    list [llength [::s5t::cands [lindex [::s5t::jingles c session-initiate] 0]]] \
        [llength [::s5t::cands $acc]] [::s5t::reports d] [::s5t::delivered $path] [::s5t::ends]
} -result {1 0 candidate-error 1 {ibb/done ibb/done}}

# A SOCKS5 proxy standing in for the account's (Tor's): it connects each
# request to 127.0.0.1 on the port asked and copies both ways. Read
# blocking: the dial it answers runs on the library's own thread.
proc ::s5t::account_proxy_start {} {
    set ::s5t::asked {}
    set ::s5t::aproxy [socket -server ::s5t::aproxy_accept -myaddr 127.0.0.1 0]
    lindex [fconfigure $::s5t::aproxy -sockname] 2
}
proc ::s5t::aproxy_accept {chan addr port} {
    fconfigure $chan -translation binary -blocking 1 -buffering none
    binary scan [read $chan 2] cucu ver n
    read $chan $n
    puts -nonewline $chan [binary format cc 5 0]
    binary scan [read $chan 4] cucucucu ver cmd rsv atyp
    switch -- $atyp {
        1 { binary scan [read $chan 4] cucucucu a b c d; set host $a.$b.$c.$d }
        3 { binary scan [read $chan 1] cu len; set host [read $chan $len] }
        default { close $chan; return }
    }
    binary scan [read $chan 2] Su target
    lappend ::s5t::asked $host:$target
    set up [socket 127.0.0.1 $target]
    fconfigure $up -translation binary -buffering none
    puts -nonewline $chan [binary format cccc 5 0 0 1][binary format ccccS 127 0 0 1 0]
    fconfigure $chan -blocking 0
    fconfigure $up -blocking 0
    fcopy $chan $up -command [list ::s5t::relay_done $chan $up]
    fcopy $up $chan -command [list ::s5t::relay_done $up $chan]
}

test s5b-proxied-account-reaches-the-proxy-through-its-own {through the account's proxy the server's proxy is still used, reached through it; nothing direct is offered} \
    {*}$::s5t::common -body {
    set ::s5t::ProxyOn 1
    # The streamhosts by name, which the account's proxy resolves (to the
    # relay): one on the loopback by its text is not dialled through a
    # proxy (the next case).
    set ::s5t::StreamhostHost relay.%d
    set aport [::s5t::account_proxy_start]
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    # Both behind Tor: their candidates are their servers' proxies only,
    # and every connection goes through the account's proxy.
    c configure -proxy [list host 127.0.0.1 port $aport username {} password {}]
    d configure -proxy [list host 127.0.0.1 port $aport username {} password {}]
    set path [::s5t::write_file pic.png 50000]
    try {
        c message send_file -chat $::s5t::RBARE -path $path
        ::s5t::until {[::s5t::both_idle]} 20000
    } finally {
        catch {close $::s5t::aproxy}
    }
    set init [lindex [::s5t::jingles c session-initiate] 0]
    set relays [list relay.capulet.lit:$::s5t::RelayPort relay.montague.lit:$::s5t::RelayPort]
    list [lmap c [::s5t::cands $init] { lindex $c 1 }] \
        [expr {[llength $::s5t::asked] > 0 && [llength [lmap a $::s5t::asked { expr {$a in $relays ? [continue] : $a} }]] == 0}] \
        [::s5t::delivered $path] [::s5t::ends]
} -result {proxy 1 1 {socks5/done socks5/done}}

test s5b-proxied-account-dials-no-loopback-candidate {through the account's proxy a peer's candidate on the loopback by its text is not dialled: the proxy may be on this device} \
    {*}$::s5t::common -body {
    set ::s5t::ProxyOn 1
    set aport [::s5t::account_proxy_start]
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    c configure -proxy [list host 127.0.0.1 port $aport username {} password {}]
    set ::tacky_s5b::LocalAddressesForTest [list $::s5t::RBARE {}]
    set path [::s5t::write_file pic.png 3000]
    try {
        c message send_file -chat $::s5t::RBARE -path $path
        ::s5t::until {[::s5t::both_idle]} 20000
    } finally {
        catch {close $::s5t::aproxy}
    }
    list [::s5t::reports c] [lsearch -all -inline $::s5t::asked 127.0.0.1:*] [::s5t::delivered $path] [::s5t::ends]
} -result {candidate-error {} 1 {ibb/done ibb/done}}

test s5b-loopback-candidate-not-dialled-off-the-loopback {a peer's candidate on the loopback is not dialled when our own addresses are not on it} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    # Romeo's address is a documentation one he cannot bind: no listener,
    # no direct candidate of his, and juliet's loopback one is not his to
    # dial.
    set ::tacky_s5b::LocalAddressesForTest [list $::s5t::RBARE 192.0.2.1 * 127.0.0.1]
    set path [::s5t::write_file pic.png 3000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::until {[::s5t::both_idle]}
    list [::s5t::reports d] [::s5t::delivered $path] [::s5t::ends]
} -result {candidate-error 1 {ibb/done ibb/done}}

test s5b-loopback-spelt-otherwise-is-not-dialled-off-the-loopback {a peer's candidate naming the loopback in any spelling (inet_aton's, IPv6's long or mapped forms, a name) is not dialled when our own addresses are not on it} \
    {*}$::s5t::common -body {
    set out {}
    set n 0
    foreach h {0 2130706433 0x7f.1 0:0:0:0:0:0:0:1 0::1 ::ffff:7f00:1 localhost} {
        ::s5t::contacts
        ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
        # Juliet's listener is on 127.0.0.1 and her candidate reaches romeo
        # spelt $h; romeo's own address is not on the loopback.
        set ::tacky_s5b::LocalAddressesForTest [list $::s5t::RBARE 192.0.2.1 * 127.0.0.1]
        set ::s5t::CandHost $h
        set path [::s5t::write_file pic-[incr n].png 3000]
        c message send_file -chat $::s5t::RBARE -path $path
        ::s5t::until {[::s5t::both_idle]}
        lappend out [list $h [::s5t::reports d] [::s5t::delivered $path]]
        foreach who {c d} { $who conn clear }
        array set ::s5t::Wire {c {} d {}}
    }
    join $out \n
} -result {0 candidate-error 1
2130706433 candidate-error 1
0x7f.1 candidate-error 1
0:0:0:0:0:0:0:1 candidate-error 1
0::1 candidate-error 1
::ffff:7f00:1 candidate-error 1
localhost candidate-error 1}

test s5b-loopback-by-text {s5b_ip_is_loopback takes every spelling of the loopback and the unspecified address, and no other address} -body {
    list [lmap a {0 0.0.0.0 127.0.0.1 127.1 2130706433 0x7f.1 0x7f000001 0177.0.0.1 ::1 [::1] 0:0:0:0:0:0:0:1 0::1 :: ::ffff:7f00:1 ::ffff:127.0.0.1 ::ffff:0.0.0.0 ::127.0.0.1 localhost LOCALHOST a.localhost} {
        expr {[s5b_ip_is_loopback $a] ? [continue] : $a}
    }] [lmap a {10.0.0.1 192.0.2.1 1.2.3.4.5 256.1.1.1 08.1.1.1 4294967296 2001:db8::1 fe80::1 ::ffff:192.0.2.1 ::2:1 1::2::3 example.org localhost.example.org} {
        expr {[s5b_ip_is_loopback $a] ? $a : [continue]}
    }]
} -result {{} {}}

test s5b-dial-remote-reaches-no-address-of-this-device {dial -remote 1 refuses, after resolving, every address of this device, a name for it included, and connects nothing; -remote 0 connects} \
    {*}$::s5t::common -body {
    set ::heard 0
    set l [socket -server {apply {{ch a p} { incr ::heard; close $ch }}} -myaddr 127.0.0.1 0]
    set port [lindex [fconfigure $l -sockname] 2]
    set x [tacky_s5b %AUTO% -client c]
    set out {}
    try {
        foreach h {127.0.0.1 0 2130706433 0x7f.1 0:0:0:0:0:0:0:1 0::1 ::ffff:7f00:1 localhost} {
            unset -nocomplain ::dialed
            $x dial $h $port [string repeat a 40] {apply {{args} { set ::dialed $args }}} -remote 1
            ::s5t::until {[info exists ::dialed]}
            lappend out [lindex $::dialed 0]
        }
        ::s5t::settle
        set before $::heard
        $x dial 127.0.0.1 $port [string repeat a 40] {apply {{args} {}}} -remote 0
        ::s5t::until {$::heard > 0}
    } finally {
        $x destroy
        close $l
    }
    list [lsort -unique $out] $before $::heard
} -result {error 0 1}

test s5b-unusable-candidates-are-dropped {a candidate on an unspecified, multicast or broadcast address, a bad port or a foreign type is never taken} \
    {*}$::s5t::common -body {
    set node [j transport -ns $::s5t::NS_S5B -sid s1 {
        j candidate -cid a -host 0.0.0.0 -jid x@y/z -port 1 -priority 5 -type direct
        j candidate -cid b -host 224.0.0.1 -jid x@y/z -port 1 -priority 5 -type direct
        j candidate -cid c -host 255.255.255.255 -jid x@y/z -port 1 -priority 5 -type direct
        j candidate -cid d -host 10.0.0.1 -jid x@y/z -port 70000 -priority 5 -type direct
        j candidate -cid e -host 10.0.0.1 -jid x@y/z -port 1 -priority 5 -type weird
        j candidate -cid f -host 10.0.0.2 -jid x@y/z -port 2 -priority 9 -type proxy
        j candidate -cid g -host 10.0.0.3 -jid x@y/z -port 3 -priority 99
        j candidate -cid g -host 10.0.0.4 -jid x@y/z -port 4 -priority 999
    }]
    lmap c [::c.jinglefile.socks5 S5bParseCandidates $node] { dict get $c cid }
} -result {g f}

test s5b-priority-is-32-bit {a candidate priority above 0xFFFFFFFF is dropped and the rest still sort, best first, by a comparison that holds for any two priorities} \
    {*}$::s5t::common -body {
    set node [j transport -ns $::s5t::NS_S5B -sid s1 {
        j candidate -cid a -host 10.0.0.1 -jid x@y/z -port 1 -priority 99999999999 -type direct
        j candidate -cid b -host 10.0.0.2 -jid x@y/z -port 2 -priority 4294967296 -type direct
        j candidate -cid c -host 10.0.0.3 -jid x@y/z -port 3 -priority 1 -type direct
        j candidate -cid d -host 10.0.0.4 -jid x@y/z -port 4 -priority 4294967295 -type direct
        j candidate -cid e -host 10.0.0.5 -jid x@y/z -port 5 -priority 0 -type proxy
    }]
    list [lmap c [::c.jinglefile.socks5 S5bParseCandidates $node] { dict get $c cid }] \
        [s5b_by_priority {priority 99999999999} {priority 0}] \
        [s5b_by_priority {priority 0} {priority 99999999999}] \
        [s5b_by_priority {priority 7} {priority 7}]
} -result {{d c e} -1 1 0}

# Connections to the listener at $port from $from that say nothing.
proc ::s5t::silent {port from n} {
    set out {}
    for {set i 0} {$i < $n} {incr i} {
        set ch [socket -myaddr [lindex $from [expr {$i % [llength $from]}]] 127.0.0.1 $port]
        fconfigure $ch -blocking 0 -translation binary
        lappend out $ch
    }
    ::s5t::settle 100
    return $out
}
# Those of $chans the listener has closed.
proc ::s5t::closed {chans} {
    lmap ch $chans {
        expr {[catch {read $ch} d] || ($d eq "" && [eof $ch]) ? $ch : [continue]}
    }
}
# A whole handshake for $dst from $from; 1 when the listener handed it over.
proc ::s5t::handshake {x port dst from} {
    unset -nocomplain ::s5t::handed
    set ch [socket -myaddr $from 127.0.0.1 $port]
    fconfigure $ch -blocking 0 -translation binary -buffering none
    puts -nonewline $ch [binary format ccc 5 1 0]
    ::s5t::settle 50
    ::s5t::read_n $ch 2
    puts -nonewline $ch [binary format ccccc 5 1 0 3 40]$dst[binary format S 0]
    ::s5t::until {[info exists ::s5t::handed]} 3000
    catch {close $ch}
    return [info exists ::s5t::handed]
}

test s5b-handshake-slots-per-address {a listener gives one address two handshake slots of its sixteen: a third connection from it closes its oldest, and silent connections from one address or from many keep the real peer out of none} \
    {*}$::s5t::common -body {
    set x [tacky_s5b %AUTO% -client c]
    set out {}
    try {
        set dst [string repeat b 40]
        set port [$x listen 127.0.0.1 $dst {apply {{ch} { set ::s5t::handed 1; close $ch }}}]
        # Three from one address: the first is closed, the two after kept.
        set three [::s5t::silent $port 127.0.0.1 3]
        lappend out [expr {[::s5t::closed $three] eq [lrange $three 0 0]}]
        # Twenty more from it: the real peer, on the same address, still gets in.
        set more [::s5t::silent $port 127.0.0.1 20]
        lappend out [::s5t::handshake $x $port $dst 127.0.0.1]
        foreach ch [concat $three $more] { catch {close $ch} }
        # Sixteen addresses, one silent connection each, fill the slots; the
        # seventeenth address closes the oldest, and the peer still gets in.
        $x listen 127.0.0.1 $dst {apply {{ch} { set ::s5t::handed 1; close $ch }}}
        set many {}
        for {set i 2} {$i <= 18} {incr i} { lappend many 127.0.0.$i }
        set wide [::s5t::silent $port $many 17]
        lappend out [expr {[::s5t::closed $wide] eq [lrange $wide 0 0]}]
        lappend out [::s5t::handshake $x $port $dst 127.0.0.30]
        foreach ch $wide { catch {close $ch} }
    } finally {
        $x destroy
    }
    set out
} -result {1 1 1 1}

# ice_relay_only (since 1.2.13): nothing names or reaches this device. No
# listener and no direct candidate either way; of the peer's candidates
# only a proxy of our own server is dialled, so with each side's proxy on
# its own server neither dials the other's and IBB carries the file.
test s5b-relay-only-offers-and-dials-nothing-but-own-proxies {under ice_relay_only both sides offer their own server's proxy alone and dial neither the peer's address nor the peer's server's proxy: both report candidate-error and IBB carries the file} \
    {*}$::s5t::common -body {
    tacky setting set -key ice_relay_only -value 1
    set ::s5t::ProxyOn 1
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 20000]
    c jinglefile send -id 51 -chat $::s5t::RBARE -to $::s5t::RFULL -path $path -encrypt 0
    ::s5t::until {[::s5t::both_idle]} 20000
    set init [lindex [::s5t::jingles c session-initiate] 0]
    set acc [lindex [::s5t::jingles d session-accept] 0]
    list [lmap c [::s5t::cands $init] {string cat [lindex $c 1] / [jid bare [lindex $c 5]]}] \
        [lmap c [::s5t::cands $acc] {string cat [lindex $c 1] / [jid bare [lindex $c 5]]}] \
        [::s5t::reports c] [::s5t::reports d] $::s5t::Activations \
        [::s5t::delivered $path] [::s5t::ends]
} -result {proxy/proxy.capulet.lit proxy/proxy.montague.lit candidate-error candidate-error {} 1 {ibb/done ibb/done}}

test s5b-relay-only-dials-our-own-proxy-alone {a responder under ice_relay_only dials of the offer's candidates only the one naming its own server's proxy, never a direct one nor another server's proxy} \
    {*}$::s5t::common -body {
    tacky setting set -key ice_relay_only -value 1
    ::s5t::contacts
    set ::s5t::dialled {}
    set t {apply {{cmd op} { lappend ::s5t::dialled [lindex $cmd 5]:[lindex $cmd 6] }}}
    mock_trace add ::tacky_s5b dial enter $t
    try {
        d conn feed [j iq -type set -from $::s5t::JFULL -to $::s5t::RFULL -id ro1 {
            j jingle -ns $::s5t::NS_JINGLE -action session-initiate -sid ft-ro -initiator $::s5t::JFULL {
                j content -creator initiator -senders initiator -name file {
                    j description -ns $::s5t::NS_FT {
                        j file { j name -body a.bin; j size -body 10 }
                    }
                    j transport -ns $::s5t::NS_S5B -sid ro -mode tcp -dstaddr x {
                        j candidate -cid c1 -host 127.0.0.1 -port 1001 -jid $::s5t::JFULL -priority 8323072 -type direct
                        j candidate -cid c2 -host 127.0.0.1 -port 1002 -jid proxy.capulet.lit -priority 655360 -type proxy
                        j candidate -cid c3 -host 127.0.0.1 -port 1003 -jid proxy.montague.lit -priority 655359 -type proxy
                    }
                }
            }
        }]
        update
        d file accept -id [dict get [::s5t::last_update d] -id]
        ::s5t::settle 500
    } finally {
        mock_trace remove ::tacky_s5b dial enter $t
    }
    set acc [lindex [::s5t::jingles d session-accept] 0]
    list [lsort -unique $::s5t::dialled] [lmap c [::s5t::cands $acc] {lindex $c 1}]
} -result {127.0.0.1:1003 {}}

test s5b-udp-mode-is-not-taken {an offer whose s5b transport is udp is unsupported-transports} \
    {*}$::s5t::common -body {
    ::s5t::contacts
    d conn feed [j iq -type set -from $::s5t::JFULL -to $::s5t::RFULL -id u1 {
        j jingle -ns $::s5t::NS_JINGLE -action session-initiate -sid ft-udp -initiator $::s5t::JFULL {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::s5t::NS_FT {
                    j file { j name -body a.bin; j size -body 10 }
                }
                j transport -ns $::s5t::NS_S5B -sid u -mode udp
            }
        }
    }]
    update
    set said {}
    foreach st [d conn get_written] {
        set jg [xsearch $st jingle -ns $::s5t::NS_JINGLE -get node]
        if {$jg ne ""} { lappend said [xsearch $jg -get @action]/[xsearch $jg reason * -get tag] }
    }
    set said
} -result session-terminate/unsupported-transports

test s5b-route-change-ends-a-direct-session {an account moving to a proxy ends a SOCKS5 transfer set up without it; the send uploads} \
    {*}$::s5t::common -body {
    c roster StoreItem [j item -jid $::s5t::RBARE -subscription both]
    ::s5t::give_caps c $::s5t::RFULL $::s5t::FEATS
    set path [::s5t::write_file pic.png 3000]
    c message send_file -chat $::s5t::RBARE -path $path
    ::s5t::until {[llength [::s5t::jingles c session-initiate]] > 0}
    set before [llength [::s5t::sids c]]
    c configure -proxy {host 127.0.0.1 port 9 username {} password {}}
    c jinglefile EndDataChannels "through a proxy"
    set crow [lindex [::s5t::rows c $::s5t::RBARE] 0]
    list $before [llength [::s5t::sids c]] [dict get $crow server_status]
} -result {1 0 uploading}

# ---- JET over SOCKS5 -----------------------------------------------------------

set ::s5t::NS_JET urn:xmpp:jingle:jet:0
set ::s5t::NS_JET_OMEMO urn:xmpp:jingle:jet-omemo:0
set ::s5t::JET_KEY [binary decode hex 00112233445566778899aabbccddeeff]
set ::s5t::JET_IV  [binary decode hex 0102030405060708090a0b0c]

test s5b-jet-file-crosses {a JET file crosses SOCKS5 as its ciphertext and lands as its plaintext} -constraints omemoBuilt \
    {*}$::s5t::common -body {
    ::s5t::contacts
    ::s5t::give_caps c $::s5t::RFULL [concat $::s5t::FEATS $::s5t::NS_JET $::s5t::NS_JET_OMEMO]
    set path [::s5t::write_file secret.bin 40000]
    set kt [dict create status ok key $::s5t::JET_KEY iv $::s5t::JET_IV device 7 trust trusted]
    mock_rename ::tacky_omemo openKeyTransport openKeyTransport.real
    mock_rename ::tacky_omemo keyTransport keyTransport.real
    mock_proc ::tacky_omemo openKeyTransport {encNode peer} [list return $kt]
    mock_proc ::tacky_omemo keyTransport {peer {len 16}} {
        return [dict create key $::s5t::JET_KEY iv $::s5t::JET_IV \
            enc [j encrypted -ns eu.siacs.conversations.axolotl]]
    }
    try {
        set started [c jinglefile send -id 21 -chat $::s5t::RBARE -to $::s5t::RFULL \
            -path $path -encrypt 1]
        ::s5t::until {[::s5t::both_idle]} 20000
    } finally {
        mock_rename ::tacky_omemo openKeyTransport {}
        mock_rename ::tacky_omemo keyTransport {}
        mock_rename ::tacky_omemo openKeyTransport.real openKeyTransport
        mock_rename ::tacky_omemo keyTransport.real keyTransport
    }
    set init [lindex [::s5t::jingles c session-initiate] 0]
    set datt [lindex [dict get [lindex [::s5t::rows d $::s5t::JBARE] 0] attachments] 0]
    list $started [llength [xsearch $init content security]] \
        [llength [xsearch $init content transport -ns $::s5t::NS_S5B]] \
        [expr {[d file read -url [dict get $datt url]] eq [::s5t::read_file $path]}] \
        [dict get [::s5t::last_update d] -transport]/[dict get [::s5t::last_update d] -state]
} -result {1 1 1 1 socks5/done}

mockrtc::uninstall
