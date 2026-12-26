# XEP-0260: the file over SOCKS5, straight or through a server's proxy: the
# candidates, the dialling, which one both take, and the stream.
#
# The transport `socks5`, between the data channel and IBB in the
# default order. Each side offers candidates in its transport (the
# initiator in the initiate or its transport-replace, the responder in
# its session-accept or transport-accept):
#
#   direct  this device's address on the route to its server (s5b.tcl
#           local_addresses) with a listener of ours on it, while the
#           session wants it; only when the account goes direct and
#           `file_transfer_p2p` is not "0"; priority 126<<16 + pref
#   proxy   the server's XEP-0065 proxy (`set_proxy`'s, else the first
#           `proxies` finds), its streamhost; priority 10<<16 + pref
#
# and tries the other's in priority order, at most S5B_MAX_CANDIDATES,
# one at a time: a TCP connect and a SOCKS5 CONNECT for the DST.ADDR of
# XEP-0260 §2.2, SHA1(SID + offerer + other) -- the transport's sid, the
# full JIDs. The first that answers success is reported in a
# transport-info <candidate-used cid/>, none <candidate-error/>. With
# both reports in, the higher priority wins, a tie going to the one the
# initiator used (§2.4); a proxy candidate is then activated by the side
# that offered it (it connects to its own proxy as well and sends the
# XEP-0065 <activate/> naming the other side, then <activated cid/>, or
# <proxy-error/>), and the bytes cross: the side that holds the file
# writes them, the other reads, and the session ends as over any
# transport (checksum, received, terminate). Both reports errors, a
# proxy error, or a stream that breaks: the initiator replaces the
# transport with IBB when the peer speaks it and the file is small
# enough, else the transfer fails and the sender uploads.
#
# Through a proxy (the account's proxy, Tor or I2P) nothing is direct:
# no listener and no direct candidate of ours, and of the peer's only
# the proxy candidates are tried, every connection -- to theirs and to
# ours -- made through the account's proxy, so the peer and its server
# learn no address of ours. A peer's candidate naming an unusable
# address (unspecified, multicast, broadcast) is never tried, nor one
# on the loopback unless our own route to the server is (a peer or a
# proxy on the same host, the rigs; never through a proxy): a loopback
# candidate would otherwise have us probe our own ports for whoever
# offers it. The loopback is judged on the text first (every spelling
# of an address literal, s5b_ip_is_loopback) and, on a direct route, on
# the addresses the host resolves to (`$s5b dial -remote`), so neither
# `2130706433` nor a name for 127.0.0.1 gets through. Through a proxy
# the proxy resolves the host: a name it takes to its own loopback
# reaches the proxy's host, which is that host's business.
#
# Under ice_relay_only (since 1.2.13) nothing names or reaches this
# device either: no listener and no direct candidate of ours, and of
# the peer's only a proxy candidate of our own server's (autofetch.tcl
# OwnService) is dialled -- never the peer's address, nor the peer's
# server's proxy, which would learn ours. Our proxy candidate is
# offered as ever, so a peer that dials it carries the file. With
# `file_transfer_p2p` "0" the address is still learnt (for that rule)
# but no listener is opened and no direct candidate offered. "0"
# does not keep a file from going direct at all: it and
# unset both send direct only where the server takes no upload of the
# file (message.tcl DirectTarget), and then without our listener --
# the data channel and the peer's or the server's proxy candidates.

tacky::type tacky_jinglefile_socks5 {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes
    # Its sessions (sessions.tcl).
    option -sessions -readonly yes

    variable client
    variable facade
    variable sessions

    # XEP-0260 §2.5's type preferences, the high half of a priority.
    typevariable S5B_TYPE_PREF {direct 126 assisted 120 tunnel 110 proxy 10}
    # A peer's candidates past this many are not tried.
    typevariable S5B_MAX_CANDIDATES 8
    # How long the candidates (the addresses, the proxies) may take to
    # gather: what has come by then is offered.
    typevariable S5B_GATHER_MS 12000
    variable s5b        ;# the XEP-0065 mechanics (s5b.tcl), "" in a build without sockets
    variable S5bGenCounter 0
    # One chunk per writable event, with no more than S5B_BUFFERED waiting
    # in the channel's own buffer, which hands the socket S5B_WRITE bytes a
    # write: Prosody's mod_proxy65 reads a relayed stream 4096 bytes at
    # a time. What ends a stall is the
    # end of the stream after the last byte (S5bHalfClose); the smaller
    # writes are the relay's own size.
    typevariable S5B_CHUNK 65536
    typevariable S5B_WRITE 4096
    typevariable S5B_BUFFERED 262144

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
        set sessions $options(-sessions)
    }

    destructor { cancel_instance_timers $selfns }

    # -- the face of a transport (switching.tcl) --------------------------------

    method here {} { expr {$s5b ne ""} }

    method takes {content} {
        set node [xsearch $content transport -ns $::tacky_jinglefile::NS_S5B -get node]
        expr {$node ne "" && [$self here] && [xsearch $node -get @sid] ne ""
            && [xsearch $node -get @mode] in {"" tcp}}
    }

    method take {jingle from content seal} {
        set node [xsearch $content transport -ns $::tacky_jinglefile::NS_S5B -get node]
        list ok [list s5b_sid [xsearch $node -get @sid] s5b_remote [$self S5bParseCandidates $node]]
    }

    method offer {sid how} {
        if {$how eq "initiate"} {
            $sessions set $sid content_name file
        } else {
            $sessions set $sid s5b_sid "" s5b_remote {}
        }
        $self S5bOffer $sid $how
    }

    # Our candidates in the accept, then the peer's tried.
    method answer {sid how} { $self S5bOffer $sid $how }

    method accepted {sid jingle from} {
        $sessions set $sid state connecting
        $self S5bTakeCandidates $sid $jingle
        $self S5bDialAll $sid
    }

    method answered {sid} {}

    # Every socket of the session's SOCKS5 transport, closed; whatever is
    # still on its way for it, dropped.
    method drop {sid} {
        if {![$sessions holds $sid]} return
        set s [$sessions get $sid]
        if {[dict get $s s5b_gen] == 0 && [dict get $s s5b_chan] eq ""} return
        set g [dict get $s s5b_gather]
        if {$g ne ""} { catch {tacky::clock after cancel [dict get $g timer]} }
        if {$s5b ne ""} {
            if {[dict get $s s5b_dial] ne ""} { $s5b cancel [dict get $s s5b_dial] }
            if {[dict get $s s5b_dst_ours] ne ""} { $s5b unlisten [dict get $s s5b_dst_ours] }
        }
        foreach k {s5b_dialed s5b_inbound s5b_chan} {
            if {[dict get $s $k] ne ""} { catch {close [dict get $s $k]} }
        }
        foreach {k v} {s5b_gen 0 s5b_gather "" s5b_dial "" s5b_dialed "" s5b_inbound ""
                s5b_chan "" s5b_used "" s5b_peer_used "" s5b_decided 0 s5b_wait ""
                s5b_queue {} s5b_local {} s5b_dst_ours "" s5b_dst_theirs ""} {
            $sessions set $sid $k $v
        }
    }

    # Every byte is with the stream (bytes.tcl): its write side is shut once
    # they are on the wire.
    method finish {sid} {
        set chan [$sessions get $sid s5b_chan]
        if {$chan ne ""} { $self S5bHalfClose $sid $chan }
    }

    # -- candidates and the stream ----------------------------------------------

    # The file is all written on the SOCKS5 stream: once the channel's
    # buffer is on the wire, our end of it is shut for writing, the end of
    # the bytestream a proxy relays on: Prosody's mod_proxy65 keeps the
    # last bytes it read in its relay until the sender's side closes.
    # The receiver reads the bytes ahead of the end, and an end after the
    # last byte is no failure on either side (S5bReadable); the session
    # still waits for the receiver's word.
    method S5bHalfClose {sid chan} {
        if {![$sessions holds $sid] || [$sessions get $sid s5b_chan] ne $chan
                || [$sessions get $sid state] ne "flushing"} return
        if {[catch {chan pending output $chan} n]} return
        if {$n > 0} {
            fileevent $chan writable [mymethod S5bHalfClose $sid $chan]
            return
        }
        catch {fileevent $chan writable {}}
        if {[catch {close $chan write} err]} {
            jlog debug "jinglefile $sid: the SOCKS5 stream's write side not shut: $err"
        }
    }

    # XEP-0260 wherever there are sockets: through a proxy too, where the
    # candidates are the server's proxy, reached through it.
    method socksUp {} {
        set s5b [tacky_s5b ${selfns}::s5b -client $client]
        if {[$s5b available]} {
            $client caps addFeature $::tacky_jinglefile::NS_S5B
        } else {
            $s5b destroy
            set s5b ""
        }
    }

    method socksDown {} { if {$s5b ne ""} { catch {$s5b destroy} } }

    # The candidates of a peer's <transport/>, checked (a priority is
    # XEP-0260's 32-bit one), best first.
    method S5bParseCandidates {node} {
        set out {}
        set seen {}
        foreach c [xsearch $node candidate] {
            lassign [xsearch $c -get {@cid @host @jid @port @priority @type}] cid host cj port prio type
            if {$type eq ""} { set type direct }
            if {$cid eq "" || $cid in $seen || $host eq "" || [s5b_ip_is_unusable $host]
                    || ![::tacky::xmpp::isint $port] || $port < 1 || $port > 65535
                    || ![::tacky::xmpp::isint $prio] || $prio < 0 || $prio > 0xFFFFFFFF
                    || ![dict exists $S5B_TYPE_PREF $type] || ![jid valid $cj]} continue
            lappend seen $cid
            lappend out [dict create cid $cid host $host jid $cj port [scan $port %d] \
                priority $prio type $type]
        }
        return [lrange [lsort -command s5b_by_priority $out] 0 [expr {$S5B_MAX_CANDIDATES - 1}]]
    }

    method S5bTakeCandidates {sid jingle} {
        set node [xsearch $jingle content transport -ns $::tacky_jinglefile::NS_S5B -get node]
        if {$node eq ""} return
        $sessions set $sid s5b_remote [$self S5bParseCandidates $node]
    }

    # The account's route: "" direct, else the proxy dict its connections take.
    method Route {} {
        if {[catch {$client cget -proxy} route]} { return "" }
        return $route
    }

    # Gather our candidates, then $action with our <transport/>: initiate,
    # accept (and try the peer's), replace, or transport-accept (and try
    # the peer's).
    method S5bOffer {sid action} {
        if {![$sessions holds $sid]} return
        set s [$sessions get $sid]
        if {[dict get $s s5b_sid] eq ""} { $sessions set $sid s5b_sid [$sessions NewSid] }
        set ssid [$sessions get $sid s5b_sid]
        set me [$client cget -jid]
        set peer [dict get $s peer]
        set route [$self Route]
        set gen [$self S5bNewGen $sid]
        $sessions set $sid s5b_route $route
        $sessions set $sid s5b_relay [$client extdisco relayOnly]
        $sessions set $sid s5b_local {}
        $sessions set $sid s5b_dst_ours [::tacky_s5b::dstaddr $ssid $me $peer]
        $sessions set $sid s5b_dst_theirs [::tacky_s5b::dstaddr $ssid $peer $me]
        $sessions set $sid s5b_gather [dict create addrs 0 proxies 0 action $action \
            timer [tacky::clock after $S5B_GATHER_MS [mymethod S5bGathered $sid $gen 1]]]
        if {$route eq ""} {
            $s5b local_addresses [mymethod S5bOnAddrs $sid $gen]
        } else {
            $self S5bOnAddrs $sid $gen {}
        }
        $s5b proxies [mymethod S5bOnProxies $sid $gen]
    }

    # A new generation of the session's SOCKS5 state: the answers to an
    # older one (a gather, a dial, a listener of a transport replaced since)
    # are dropped.
    method S5bNewGen {sid} {
        set gen [incr S5bGenCounter]
        $sessions set $sid s5b_gen $gen
        return $gen
    }

    method S5bCurrent {sid gen} {
        return [expr {[$sessions holds $sid] && [$sessions get $sid s5b_gen] == $gen}]
    }

    method S5bOnAddrs {sid gen addrs} {
        if {![$self S5bCurrent $sid $gen]} return
        # Our route to the server on the loopback: a peer's loopback
        # candidate may then be one beside us (S5bDialAll).
        set lo 0
        foreach a $addrs { if {[s5b_ip_is_loopback $a]} { set lo 1 } }
        $sessions set $sid s5b_loopback $lo
        set direct {}
        if {[llength $addrs] && [tacky_setting_get $client file_transfer_p2p 1] ne "0"
                && ![$sessions getor $sid s5b_relay 0]} {
            set port [$s5b listen $addrs [$sessions get $sid s5b_dst_ours] \
                [mymethod S5bInbound $sid $gen]]
            if {$port > 0} {
                set me [$client cget -jid]
                set i 0
                foreach a $addrs {
                    lappend direct [dict create cid [$self S5bCid] host $a jid $me port $port \
                        type direct priority [expr {(126 << 16) + 65535 - $i}]]
                    incr i
                }
            }
        }
        $sessions set $sid s5b_local [list {*}$direct {*}[$sessions get $sid s5b_local]]
        $sessions set $sid s5b_gather [dict replace [$sessions get $sid s5b_gather] addrs 1]
        $self S5bGathered $sid $gen 0
    }

    method S5bOnProxies {sid gen proxies} {
        if {![$self S5bCurrent $sid $gen]} return
        set pick [$self PickProxy $proxies]
        if {$pick ne ""} {
            set local [$sessions get $sid s5b_local]
            lappend local [dict create cid [$self S5bCid] \
                host [dict get $pick host] jid [dict get $pick jid] port [dict get $pick port] \
                type proxy priority [expr {(10 << 16) + 65535}]]
            $sessions set $sid s5b_local $local
        }
        $sessions set $sid s5b_gather [dict replace [$sessions get $sid s5b_gather] proxies 1]
        $self S5bGathered $sid $gen 0
    }

    # The proxy our candidates name: `set_proxy`'s when the server lists
    # it, else the first; "" for none.
    method PickProxy {proxies} {
        set want [$facade StateGet jinglefile_prefs proxy]
        foreach p $proxies {
            if {$want ne "" && ([string equal -nocase [dict get $p jid] $want]
                    || [string equal -nocase [jid bare [dict get $p jid]] $want])} { return $p }
        }
        return [lindex $proxies 0]
    }

    method S5bGathered {sid gen force} {
        if {![$self S5bCurrent $sid $gen]} return
        set g [$sessions get $sid s5b_gather]
        if {$g eq ""} return
        if {!$force && !([dict get $g addrs] && [dict get $g proxies])} return
        catch {tacky::clock after cancel [dict get $g timer]}
        $sessions set $sid s5b_gather ""
        set s [$sessions get $sid]
        set node [$self S5bTransportNode $sid]
        jlog debug "direct transfer $sid: SOCKS5 candidates [lmap c [dict get $s s5b_local] {
            format %s:%s/%s [dict get $c host] [dict get $c port] [dict get $c type]}]"
        switch -- [dict get $g action] {
            initiate { $facade ShipInitiate $sid $node }
            accept {
                $facade ShipAccept $sid $node
                $self S5bDialAll $sid
            }
            replace {
                $facade ShipReplace $sid $node
            }
            transport-accept {
                $facade SendTransportVerdict $sid transport-accept $node
                $self S5bDialAll $sid
            }
        }
    }

    # Our <transport/>: the sid, our DST.ADDR, the mode (the initiator's
    # to give, XEP-0260 §2.2), our candidates.
    method S5bTransportNode {sid} {
        set s [$sessions get $sid]
        set attrs [list -sid [dict get $s s5b_sid] -dstaddr [dict get $s s5b_dst_ours]]
        if {[dict get $s initiator]} { lappend attrs -mode tcp }
        set cands [dict get $s s5b_local]
        return [j transport -ns $::tacky_jinglefile::NS_S5B {*}$attrs {
            foreach c $cands {
                j candidate -ns $::tacky_jinglefile::NS_S5B -cid [dict get $c cid] -host [dict get $c host] \
                    -jid [dict get $c jid] -port [dict get $c port] \
                    -priority [dict get $c priority] -type [dict get $c type]
            }
        }]
    }

    method S5bCid {} {
        binary scan [tacky::omemo::random 6] H* hex
        return $hex
    }

    # Try the peer's candidates, best first, one at a time.
    method S5bDialAll {sid} {
        if {![$sessions holds $sid]} return
        set s [$sessions get $sid]
        set route [dict get $s s5b_route]
        set ownLoopback [dict get $s s5b_loopback]
        set queue {}
        set relay [dict getdef $s s5b_relay 0]
        foreach c [dict get $s s5b_remote] {
            if {$route ne "" && [dict get $c type] ne "proxy"} continue
            # ice_relay_only: our own server's proxy alone, never the
            # peer's address nor another server's proxy.
            if {$relay && ([dict get $c type] ne "proxy" || ![$client file OwnService [dict get $c jid]])} continue
            if {[s5b_ip_is_loopback [dict get $c host]] && !$ownLoopback} continue
            lappend queue $c
        }
        $sessions set $sid s5b_queue $queue
        $self S5bDialNext $sid [dict get $s s5b_gen]
    }

    method S5bDialNext {sid gen} {
        if {![$self S5bCurrent $sid $gen]} return
        set queue [$sessions get $sid s5b_queue]
        if {[llength $queue] == 0} {
            $sessions set $sid s5b_dial ""
            $sessions set $sid s5b_used error
            $self S5bInfo $sid [j candidate-error -ns $::tacky_jinglefile::NS_S5B]
            $self S5bDecide $sid
            return
        }
        set c [lindex $queue 0]
        $sessions set $sid s5b_queue [lrange $queue 1 end]
        set route [$sessions get $sid s5b_route]
        $sessions set $sid s5b_dial [$s5b dial [dict get $c host] [dict get $c port] \
            [$sessions get $sid s5b_dst_theirs] [mymethod S5bOnDial $sid $gen [dict get $c cid]] \
            -proxy $route -remote [expr {![$sessions get $sid s5b_loopback]}]]
    }

    method S5bOnDial {sid gen cid result {chan ""}} {
        if {![$self S5bCurrent $sid $gen]} {
            if {$result eq "ok"} { catch {close $chan} }
            return
        }
        $sessions set $sid s5b_dial ""
        if {$result ne "ok"} {
            jlog debug "direct transfer $sid: SOCKS5 candidate $cid: $chan"
            $self S5bDialNext $sid $gen
            return
        }
        $sessions set $sid s5b_dialed $chan
        $sessions set $sid s5b_used $cid
        $self S5bInfo $sid [j candidate-used -ns $::tacky_jinglefile::NS_S5B -cid $cid]
        $self S5bDecide $sid
    }

    # The peer connected to our listener with this session's DST.ADDR.
    method S5bInbound {sid gen chan} {
        if {![$self S5bCurrent $sid $gen] || [$sessions get $sid s5b_inbound] ne ""} {
            catch {close $chan}
            return
        }
        $sessions set $sid s5b_inbound $chan
    }

    # A transport-info of the SOCKS5 transport: the peer's report, its
    # activation, its proxy's failure.
    method HandleS5bInfo {sid jingle} {
        set s [$sessions get $sid]
        set node [xsearch $jingle content transport -ns $::tacky_jinglefile::NS_S5B -get node]
        if {$node eq "" || [xsearch $node -get @sid] ne [dict get $s s5b_sid]} return
        set used [xsearch $node candidate-used -get @cid]
        if {[llength [xsearch $node candidate-used]] > 0} {
            if {[dict get $s s5b_peer_used] ne ""} return
            # Only a candidate we offered counts; anything else is no use.
            set known 0
            foreach c [dict get $s s5b_local] { if {[dict get $c cid] eq $used} { set known 1 } }
            # Not [expr {$known ? $used : ...}]: expr hands back a cid that
            # reads as a number in its canonical form (6055e0473195 as Inf,
            # 012345678901 as 12345678901), which then names no candidate.
            if {!$known} { set used error }
            $sessions set $sid s5b_peer_used $used
            $self S5bDecide $sid
        } elseif {[llength [xsearch $node candidate-error]] > 0} {
            if {[dict get $s s5b_peer_used] ne ""} return
            $sessions set $sid s5b_peer_used error
            $self S5bDecide $sid
        } elseif {[llength [xsearch $node activated]] > 0} {
            if {[dict get $s s5b_wait] ne "" && [xsearch $node activated -get @cid] eq [dict get $s s5b_wait]} {
                $sessions set $sid s5b_wait ""
                $self S5bReady $sid [dict get $s s5b_dialed]
            }
        } elseif {[llength [xsearch $node proxy-error]] > 0} {
            if {[dict get $s s5b_wait] ne ""} {
                $self S5bFailed $sid "the peer's proxy failed"
            }
        }
    }

    # Both reports in: the candidate nominated (XEP-0260 §2.4), and the
    # stream it gives.
    method S5bDecide {sid} {
        if {![$sessions holds $sid]} return
        set s [$sessions get $sid]
        set ours [dict get $s s5b_used]
        set theirs [dict get $s s5b_peer_used]
        if {$ours eq "" || $theirs eq "" || [dict get $s s5b_decided]} return
        $sessions set $sid s5b_decided 1
        if {$ours eq "error" && $theirs eq "error"} {
            $self S5bFailed $sid "no SOCKS5 candidate connected either way"
            return
        }
        set remote [s5b_find [dict get $s s5b_remote] $ours]
        set local [s5b_find [dict get $s s5b_local] $theirs]
        if {$remote eq ""} {
            set pick local
        } elseif {$local eq ""} {
            set pick remote
        } elseif {[dict get $remote priority] != [dict get $local priority]} {
            set pick [expr {[dict get $remote priority] > [dict get $local priority] ? "remote" : "local"}]
        } else {
            # A tie: the candidate the initiator used.
            set pick [expr {[dict get $s initiator] ? "remote" : "local"}]
        }
        if {$pick eq "remote"} {
            # The peer's candidate, which we dialled: ours to keep; a proxy
            # of theirs waits for their <activated/>.
            catch {close [dict get $s s5b_inbound]}
            $sessions set $sid s5b_inbound ""
            jlog debug "direct transfer $sid: SOCKS5 over the peer's [dict get $remote type] candidate [dict get $remote cid]"
            if {[dict get $remote type] eq "proxy"} {
                $sessions set $sid s5b_wait [dict get $remote cid]
                return
            }
            $self S5bReady $sid [dict get $s s5b_dialed]
            return
        }
        catch {close [dict get $s s5b_dialed]}
        $sessions set $sid s5b_dialed ""
        jlog debug "direct transfer $sid: SOCKS5 over our [dict get $local type] candidate [dict get $local cid]"
        if {[dict get $local type] eq "proxy"} {
            $self S5bActivate $sid $local
            return
        }
        set chan [dict get $s s5b_inbound]
        $sessions set $sid s5b_inbound ""
        if {$chan eq ""} {
            $self S5bFailed $sid "the peer used our candidate, but nothing connected to it"
            return
        }
        $self S5bReady $sid $chan
    }

    # Our proxy was nominated: we connect to it too, as the requester, and
    # activate the stream for the peer (XEP-0065 §6.3).
    method S5bActivate {sid cand} {
        set s [$sessions get $sid]
        set gen [dict get $s s5b_gen]
        $sessions set $sid s5b_dial [$s5b dial [dict get $cand host] [dict get $cand port] \
            [dict get $s s5b_dst_ours] [mymethod S5bOnOwnProxy $sid $gen $cand] \
            -proxy [dict get $s s5b_route]]
    }

    method S5bOnOwnProxy {sid gen cand result {chan ""}} {
        if {![$self S5bCurrent $sid $gen]} {
            if {$result eq "ok"} { catch {close $chan} }
            return
        }
        $sessions set $sid s5b_dial ""
        if {$result ne "ok"} {
            $self S5bInfo $sid [j proxy-error -ns $::tacky_jinglefile::NS_S5B]
            $self S5bFailed $sid "our proxy: $chan"
            return
        }
        $sessions set $sid s5b_dialed $chan
        $s5b activate [dict get $cand jid] [$sessions get $sid s5b_sid] \
            [$sessions get $sid peer] [mymethod S5bOnActivated $sid $gen [dict get $cand cid]]
    }

    method S5bOnActivated {sid gen cid result {why ""}} {
        if {![$self S5bCurrent $sid $gen]} return
        if {$result ne "ok"} {
            $self S5bInfo $sid [j proxy-error -ns $::tacky_jinglefile::NS_S5B]
            $self S5bFailed $sid $why
            return
        }
        $self S5bInfo $sid [j activated -ns $::tacky_jinglefile::NS_S5B -cid $cid]
        $self S5bReady $sid [$sessions get $sid s5b_dialed]
    }

    # A transport-info of ours carrying $child.
    method S5bInfo {sid child} {
        set s [$sessions get $sid]
        set jingle [j jingle -ns $::tacky_jinglefile::NS_JINGLE -action transport-info -sid $sid {
            j content -creator initiator -name [dict get $s content_name] {
                j transport -ns $::tacky_jinglefile::NS_S5B -sid [dict get $s s5b_sid] {
                    j #as-is $child
                }
            }
        }]
        $client iq request -type set -to [dict get $s peer] -payload $jingle
    }

    # The SOCKS5 transport did not come up. The initiator moves on (IBB,
    # or the sender's upload); the responder waits for its word (a
    # transport-replace or a terminate), which the connect timer bounds.
    method S5bFailed {sid why} {
        if {![$sessions holds $sid]} return
        if {[$sessions get $sid initiator]} {
            $facade OnTransportFailed $sid "SOCKS5: $why"
            return
        }
        jlog inform "direct transfer $sid: SOCKS5: $why; waiting for the initiator"
    }

    # The nominated stream: the side holding the file writes it, the
    # other reads.
    method S5bReady {sid chan} {
        if {![$sessions holds $sid]} return
        if {$chan eq ""} {
            $self S5bFailed $sid "no stream"
            return
        }
        $sessions set $sid s5b_chan $chan
        $sessions set $sid s5b_dialed ""
        fconfigure $chan -blocking 0 -translation binary -buffering full -buffersize $S5B_WRITE
        $sessions set $sid state active
        $sessions ArmStallTimer $sid
        fileevent $chan readable [mymethod S5bReadable $sid $chan]
        if {[$sessions get $sid direction] eq "send"} {
            if {[catch {$facade OpenWire $sid} err]} {
                $sessions Fail $sid "cannot read the file: $err" failed-application 1
                return
            }
            fileevent $chan writable [mymethod S5bPump $sid $chan]
        }
    }

    method S5bPump {sid chan} {
        if {[$sessions holds $sid] && [$sessions get $sid state] eq "active"
                && [chan pending output $chan] > $S5B_BUFFERED} return
        set chunk [$facade feed $sid $S5B_CHUNK]
        if {![string length $chunk]} {
            # All of it went, or the session goes on without this stream.
            if {![$sessions holds $sid] || [$sessions get $sid state] ne "flushing"} {
                catch {fileevent $chan writable {}}
            }
            return
        }
        if {[catch {puts -nonewline $chan $chunk; flush $chan} err]} {
            fileevent $chan writable {}
            $facade OnTransportFailed $sid "SOCKS5: $err"
            return
        }
        $facade gone $sid [string length $chunk]
    }

    method S5bReadable {sid chan} {
        if {![$sessions holds $sid] || [$sessions get $sid s5b_chan] ne $chan} {
            catch {fileevent $chan readable {}}
            return
        }
        if {[catch {read $chan} data]} {
            fileevent $chan readable {}
            $facade OnTransportFailed $sid "SOCKS5: $data"
            return
        }
        if {[string length $data] && [$sessions get $sid direction] eq "recv"} {
            $facade OnBytes $sid $data
            if {![$sessions holds $sid]} return
        }
        if {[eof $chan]} {
            fileevent $chan readable {}
            set state [$sessions get $sid state]
            if {$state in {active connecting}} {
                $facade OnTransportFailed $sid "the SOCKS5 stream closed early"
            }
        }
    }

    # proxies -acc A -command CB ?-onerror E? ?-refresh 1?: the server's
    # XEP-0065 proxies, {{jid J host H port N} ...}; {} in a build without
    # sockets or when the server lists none.
    method proxies {args} {
        array set opts {-command "" -onerror "" -refresh 0}
        array set opts $args
        if {$opts(-command) eq ""} { error "jinglefile proxies: -command required" }
        if {$s5b eq ""} {
            {*}$opts(-command) {}
            return
        }
        $s5b proxies $opts(-command) [string is true -strict $opts(-refresh)]
    }

    # proxy -acc A -command CB: the proxy our candidates name, '' for none.
    method proxy {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        if {$opts(-command) eq ""} { error "jinglefile proxy: -command required" }
        if {$s5b eq ""} {
            {*}$opts(-command) ""
            return
        }
        $s5b proxies [list apply {{self cmd proxies} {
            set p [$self PickProxy $proxies]
            {*}$cmd [if {$p ne ""} {dict get $p jid}]
        }} $self $opts(-command)]
    }
}
namespace eval ::tacky_jinglefile_socks5 { namespace path [list ::tacky_jinglefile {*}[namespace path]] }

# lsort -command: the higher XEP-0260 priority first.
proc s5b_by_priority {a b} {
    set pa [dict get $a priority]
    set pb [dict get $b priority]
    return [expr {$pa > $pb ? -1 : $pa < $pb ? 1 : 0}]
}

# The candidate of $list with cid $cid, "" for none (or `error`).
proc s5b_find {list cid} {
    foreach c $list {
        if {[dict get $c cid] eq $cid} { return $c }
    }
    return ""
}
