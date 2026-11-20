# XEP-0215 External Service Discovery — fetches STUN/TURN servers from
# the user's XMPP server on demand. The calls module triggers a fetch
# right before it needs a peer connection (caller: on <proceed>, callee:
# on session-initiate) so whatever the server advertises feeds straight
# into tacky::media createPeer -ice-servers. No fallback: if the server doesn't
# support extdisco, calls run with host candidates only (LAN-reachable
# peers will still connect; everything else needs the server admin to
# wire up a TURN service).
#
# Public API:
#   $client extdisco fetch -command $cmd
#     Sends one extdisco iq to our server. Asynchronously invokes
#       {*}$cmd $iceServerUrls
#     where $iceServerUrls is a list of libdatachannel URL strings,
#     e.g. {stun:stun.example.com:3478
#           turn:user%2Bid:hmac%2Bsig@turn.example.com:3478?transport=udp}
#     The list is empty when extdisco is unsupported by the server,
#     returns an error or no usable entries, or the request times out.
#
# A service the server marks restricted and lists without a username and
# password has them asked for (XEP-0215 §3.3, <credentials/>) before the
# list is answered, within the same timeout; one that will not get them is
# left out. A service whose credentials' expires stamp has passed is left
# out too. The answer is kept for the account until the earliest expires of
# the credentials in it (less EXPIRY_MARGIN_MS), for CACHE_PLAIN_MS when
# none carries credentials, and not at all when one carries credentials
# with no expires; a fresh stream drops it. A fetch the cache can answer
# calls back before it returns.
#
# The installation setting `ice_relay_only` (since 1.2.13; "1" on, unset or
# anything else off): no peer is to learn this device's address, so a pc
# is built with the ICE transport policy relay over the TURN services alone
# (relayOnly, extdisco_turn_only), and the calls and file transfers that
# take one fail or pick another transport where the server lists none.
#
#   $client extdisco relayOnly            -> 0|1, read now
#   extdisco_turn_only $iceServerUrls     -> the turn:/turns: URLs alone
#   extdisco_relay_candidate $cand        -> a relay's candidate, its related
#                                            address hidden; "" for any other
#   extdisco_relay_sdp $sdp               -> the SDP with those alone

# The TURN services of an ICE server list (relay-only pcs: a STUN service
# would only tell its host our address, which relay never asks for).
proc extdisco_turn_only {servers} {
    return [lsearch -all -inline -regexp $servers {^turns?:}]
}

# A local candidate (SDP attribute form, with or without its "candidate:"
# prefix) as a relay-only pc may send it: "" for anything but a TURN
# relay's (`typ relay`), which would give the peer an address of ours; a
# relay's with its related address made 0.0.0.0 port 0, since an ICE agent
# names the server-reflexive address it was allocated from there (RFC 8445
# 5.1.2.1 says it is a choice; a browser hides it the same way).
proc extdisco_relay_candidate {cand} {
    set prefix ""
    if {[string match candidate:* $cand]} {
        set prefix candidate:
        set cand [string range $cand 10 end]
    }
    set f [regexp -inline -all {\S+} $cand]
    set i [lsearch -exact $f typ]
    if {$i < 0 || [lindex $f [expr {$i + 1}]] ne "relay"} { return "" }
    set i [lsearch -exact $f raddr]
    if {$i >= 0} { lset f [expr {$i + 1}] 0.0.0.0 }
    set i [lsearch -exact $f rport]
    if {$i >= 0} { lset f [expr {$i + 1}] 0 }
    return $prefix[join $f " "]
}

# An SDP as a relay-only pc may send it: each a=candidate line through
# extdisco_relay_candidate, the ones it refuses taken out, should the
# backend have gathered anything but relays.
proc extdisco_relay_sdp {sdp} {
    set out {}
    foreach line [split $sdp \n] {
        set l [string trimright $line \r]
        if {[string match a=candidate:* $l]} {
            set c [extdisco_relay_candidate [string range $l 2 end]]
            if {$c eq ""} continue
            set line a=$c[string range $line [string length $l] end]
        }
        lappend out $line
    }
    return [join $out \n]
}

snit::type tacky_extdisco {
    option -client -readonly yes

    typevariable NS         urn:xmpp:extdisco:2
    typevariable TIMEOUT_MS 8000
    # How long an answer is kept when none of its services has credentials
    # (STUN only), and how long before its credentials expire a kept one is
    # asked for again.
    typevariable CACHE_PLAIN_MS   3600000
    typevariable EXPIRY_MARGIN_MS 30000

    variable client
    variable Pending        ;# id -> dict {cb timer services waiting}
    variable Counter 0
    variable Cache ""       ;# {until_us servers}, "" when nothing is kept

    constructor args {
        $self configurelist $args
        set client $options(-client)
        array set Pending {}
        $client bus subscribe $self <Ready> [mymethod OnReady]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        foreach id [array names Pending] {
            catch {after cancel [dict get $Pending($id) timer]}
        }
    }

    # A new session (not a resumed one) may be on another server, or on one
    # whose TURN secret changed: nothing kept outlives it.
    # (<Ready> is published for a fresh session only; a resumed one is
    # <Resumed>.)
    method OnReady {args} {
        set Cache ""
    }

    # ice_relay_only, read now (the file header).
    method relayOnly {} {
        return [expr {[tacky_setting_get $client ice_relay_only 0] eq "1"}]
    }

    method fetch {args} {
        array set opts {-command ""}
        array set opts $args
        if {$opts(-command) eq ""} {
            error "extdisco fetch: -command required"
        }
        if {$Cache ne "" && [clock microseconds] < [lindex $Cache 0]} {
            {*}$opts(-command) [lindex $Cache 1]
            return
        }
        set id [incr Counter]
        set timer [after $TIMEOUT_MS [mymethod OnTimeout $id]]
        set Pending($id) [dict create cb $opts(-command) timer $timer \
            services {} waiting 0]
        $client iq request -type get \
            -to [jid domain [$client cget -jid]] \
            -payload [j services -ns $NS] \
            -command [mymethod OnResult $id]
    }

    # iq response, or the iq layer's own timeout. Either can arrive after our
    # shorter timer resolved the request; the Pending guard absorbs that.
    method OnResult {id stanza} {
        if {![info exists Pending($id)]} return
        set type_ [xsearch $stanza -get @type]
        if {$type_ ne "result"} {
            jlog inform "extdisco: server returned type=$type_; assuming unsupported"
            $self Resolve $id
            return
        }
        set services {}
        xsearch $stanza services service -script svcNode {
            lappend services $svcNode
        }
        # Restricted services listed without credentials have them asked
        # for, one request each; the list is answered when all are back.
        set index 0
        foreach svc $services {
            if {[$self NeedsCredentials $svc]} {
                dict incr Pending($id) waiting
                $client iq request -type get \
                    -to [jid domain [$client cget -jid]] \
                    -payload [$self CredentialsRequest $svc] \
                    -command [mymethod OnCredentials $id $index]
            }
            incr index
        }
        dict set Pending($id) services $services
        if {[dict get $Pending($id) waiting] == 0} {
            $self Resolve $id
        }
    }

    # restricted is xs:boolean: true or 1.
    method NeedsCredentials {svc} {
        set r [string tolower [xsearch $svc -get @restricted]]
        if {$r ni {true 1}} { return 0 }
        return [expr {[xsearch $svc -get @username] eq ""}]
    }

    # <credentials><service host type port?/></credentials> (§3.3): the
    # port only narrows it among services on the same host and type.
    method CredentialsRequest {svc} {
        set sOpts [list -host [xsearch $svc -get @host] -type [xsearch $svc -get @type]]
        set port [xsearch $svc -get @port]
        if {$port ne ""} { lappend sOpts -port $port }
        return [j credentials -ns $NS {
            j service {*}$sOpts
        }]
    }

    # The answer to one credentials request: its service's username,
    # password and expires land on the listed service (the one the answer
    # names, by host and type, and the one we asked about otherwise). An
    # error leaves the service without them, and so out of the list.
    method OnCredentials {id index stanza} {
        if {![info exists Pending($id)]} return
        set services [dict get $Pending($id) services]
        set svc [lindex $services $index]
        if {[xsearch $stanza -get @type] eq "result"} {
            set got ""
            xsearch $stanza credentials service -script c {
                if {$got eq "" && [xsearch $c -get @host] eq [xsearch $svc -get @host]
                        && [xsearch $c -get @type] eq [xsearch $svc -get @type]} {
                    set got $c
                }
            }
            if {$got ne ""} {
                foreach a {username password expires} {
                    set v [xsearch $got -get @$a]
                    if {$v ne ""} { dict set svc attrs $a $v }
                }
                dict set svc attrs restricted false
            }
        } else {
            jlog inform "extdisco: no credentials for [xsearch $svc -get @type]:[xsearch $svc -get @host]"
        }
        lset services $index $svc
        dict set Pending($id) services $services
        dict incr Pending($id) waiting -1
        if {[dict get $Pending($id) waiting] <= 0} {
            $self Resolve $id
        }
    }

    method OnTimeout {id} {
        if {![info exists Pending($id)]} return
        jlog inform "extdisco: no response after ${TIMEOUT_MS}ms"
        # What is in hand counts except what still waits for credentials.
        dict set Pending($id) cacheable 0
        $self Resolve $id
    }

    # Answer a fetch with the usable services it has: URLs for every
    # service with what it needs, none whose credentials have expired or
    # never came. The answer is kept as the file header says.
    method Resolve {id} {
        set p $Pending($id)
        unset Pending($id)
        catch {after cancel [dict get $p timer]}
        set now [clock microseconds]
        set until [expr {$now + $CACHE_PLAIN_MS * 1000}]
        set cacheable [expr {![dict exists $p cacheable] || [dict get $p cacheable]}]
        set servers {}
        foreach svc [dict get $p services] {
            if {[$self NeedsCredentials $svc]} continue
            set expires [xsearch $svc -get @expires]
            if {[xsearch $svc -get @username] ne ""} {
                if {$expires eq ""} {
                    set cacheable 0
                } else {
                    set at [ParseTimestamp $expires]
                    if {$at eq "" || $at <= $now} continue
                    set until [expr {min($until, $at - $EXPIRY_MARGIN_MS * 1000)}]
                }
            }
            set url [$self BuildIceUrl $svc]
            if {$url ne ""} { lappend servers $url }
        }
        if {[llength $servers] == 0} {
            jlog inform "extdisco: server advertised no usable STUN/TURN entries"
            set cacheable 0
        }
        if {$cacheable && $until > $now} {
            set Cache [list $until $servers]
        }
        {*}[dict get $p cb] $servers
    }

    # Render one XEP-0215 <service> as a libdatachannel ICE URL.
    # Returns "" if type/host/port are missing or the type isn't an
    # ICE scheme we know how to feed into libdatachannel.
    method BuildIceUrl {svcNode} {
        set type_     [xsearch $svcNode -get @type]
        set host      [xsearch $svcNode -get @host]
        set port      [xsearch $svcNode -get @port]
        set transport [xsearch $svcNode -get @transport]
        set username  [xsearch $svcNode -get @username]
        set password  [xsearch $svcNode -get @password]
        if {$host eq ""} { return "" }
        switch -- $type_ {
            stun - stuns - turn - turns {}
            default { return "" }
        }
        # XEP-0215 §3 only recommends a port: a service without one is at
        # its type's default (RFC 7064/7065: 3478, and 5349 over TLS), which
        # the URL names so every ICE stack reads it the same (PA2 L14 of
        # 2026-11-20; before, such a service was dropped and calls behind
        # NAT went without STUN/TURN).
        if {$port eq ""} {
            set port [expr {$type_ in {stuns turns} ? 5349 : 3478}]
        }
        # The server's words become parts of a URL: a port that is not a
        # port, a transport that is not one, or a host with a character
        # that ends the authority (/ ? # @, a space) would make it a URL of
        # the server's own design, so such a service is left out.
        if {![regexp {^[0-9]{1,5}$} $port] || $port < 1 || $port > 65535} { return "" }
        if {$transport ne "" && [string tolower $transport] ni {udp tcp}} { return "" }
        if {![regexp {^(\[[0-9A-Fa-f:.]+\]|[0-9A-Za-z.:_-]+)$} $host]} { return "" }
        set userinfo ""
        if {$type_ in {turn turns} && $username ne ""} {
            set userinfo "[$self UrlEncode $username]:[$self UrlEncode $password]@"
        }
        set query ""
        if {$type_ in {turn turns} && $transport ne ""} {
            set query "?transport=[string tolower $transport]"
        }
        # An IPv6 literal goes in brackets (RFC 3986 IP-literal), or the
        # colons of the address run into the port's and nothing can parse
        # the result: Firefox refuses the whole ICE server list with
        # NS_ERROR_UNEXPECTED over one such entry. XEP-0215 hands the address
        # over bare, as a server's own config has it.
        if {[string match *:* $host] && ![string match {\[*} $host]} {
            set host "\[$host\]"
        }
        return "$type_:$userinfo$host:$port$query"
    }

    # Percent-encode per RFC 3986 unreserved set. TURN userinfo from
    # prosody's mod_turn_external is base64 (so / + =), which can't go
    # raw into the URL's userinfo segment without being interpreted.
    # A character outside ASCII is its UTF-8 bytes, each percent-encoded
    # (RFC 3986 §2.5): its code point as one %XX would be the wrong
    # character, or no valid escape at all above U+00FF.
    method UrlEncode {s} {
        set out ""
        foreach c [split [encoding convertto utf-8 $s] ""] {
            if {[regexp {[A-Za-z0-9._~-]} $c]} {
                append out $c
            } else {
                append out [format "%%%02X" [scan $c %c]]
            }
        }
        return $out
    }
}
