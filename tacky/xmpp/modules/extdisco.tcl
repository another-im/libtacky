# XEP-0215 External Service Discovery — fetches STUN/TURN servers from
# the user's XMPP server on demand. The calls module triggers a fetch
# right before it needs a peer connection (caller: on <proceed>, callee:
# on session-initiate) so whatever the server advertises feeds straight
# into tacky::media createPeer -ice-servers.
#
# The MUX service's TURN (since 1.3.0-rc1): when our server answers no
# services (an error, Prosody without the feature, or an empty
# <services/>), the same request goes to the MUX service of our domain
# that offers XEP-0215 itself (disco#info lists both
# https://ns.another.im/mux/0 and urn:xmpp:extdisco:2), and its answer is
# used exactly as the server's: credentials asked for, expiry, the cache,
# relay-only. A server that lists services of its own keeps them, usable
# or not, and a server that does not answer in time is not passed over;
# nothing is mixed. The service is the first such item of the domain's
# disco walk (tacky_search, run at each fresh session; a fetch before the
# walk is done finds none) or, in a client without that module (the call
# tier), of a walk of its own (disco#items, then disco#info of each, at
# most MAX_ITEMS) within the fetch's timeout, and only one on our domain
# or a domain under it: an item of another server is never asked. The service found is kept
# for the session, and forgotten when it fails to answer. Without one,
# calls run with host candidates only, as before (LAN-reachable peers
# will still connect; everything else needs a TURN service).
#
# Public API:
#   $client extdisco fetch -command $cmd
#     Sends one extdisco iq to our server (and to the MUX service, as
#     above, when the server lists none). Asynchronously invokes
#       {*}$cmd $iceServerUrls
#     where $iceServerUrls is a list of libdatachannel URL strings,
#     e.g. {stun:stun.example.com:3478
#           turn:user%2Bid:hmac%2Bsig@turn.example.com:3478?transport=udp}
#     The list is empty when neither the server nor a MUX service lists
#     usable entries, or the request times out.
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

tacky::type tacky_extdisco {
    option -client -readonly yes

    typevariable NS         urn:xmpp:extdisco:2
    typevariable TIMEOUT_MS 8000
    # How long an answer is kept when none of its services has credentials
    # (STUN only), and how long before its credentials expire a kept one is
    # asked for again.
    typevariable CACHE_PLAIN_MS   3600000
    typevariable EXPIRY_MARGIN_MS 30000
    # The MUX service (the file header): the feature it shares with us,
    # and the most items of the domain a walk of our own asks of.
    typevariable NS_MUX   https://ns.another.im/mux/0
    typevariable MAX_ITEMS 50

    variable client
    variable Pending        ;# id -> dict {cb timer services waiting to fallback}
    variable Counter 0
    variable Cache ""       ;# {until_us servers}, "" when nothing is kept
    # The MUX service asked when the server lists nothing: its JID, "none"
    # when this session's walk found none, "" not looked for yet.
    variable Service ""
    # Our own walks in flight (the call tier): id -> {left N order {..} found {..}}
    variable Walks -array {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        array set Pending {}
        $client bus subscribe $self <Ready> [mymethod OnReady]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        foreach id [array names Pending] {
            catch {tacky::clock after cancel [dict get $Pending($id) timer]}
        }
        array unset Walks
    }

    # A new session (not a resumed one) may be on another server, or on one
    # whose TURN secret changed: nothing kept outlives it.
    # (<Ready> is published for a fresh session only; a resumed one is
    # <Resumed>.)
    method OnReady {args} {
        set Cache ""
        set Service ""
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
        if {$Cache ne "" && [tacky::clock microseconds] < [lindex $Cache 0]} {
            {*}$opts(-command) [lindex $Cache 1]
            return
        }
        set id [incr Counter]
        set timer [tacky::clock after $TIMEOUT_MS [mymethod OnTimeout $id]]
        set Pending($id) [dict create cb $opts(-command) timer $timer \
            services {} waiting 0 to [jid domain [$client cget -jid]] fallback 0]
        $self Ask $id
    }

    # The <services/> request of fetch $id, to the entity it is at now.
    method Ask {id} {
        $client iq request -type get -to [dict get $Pending($id) to] \
            -payload [j services -ns $NS] \
            -command [mymethod OnResult $id]
    }

    # iq response, or the iq layer's own timeout. Either can arrive after our
    # shorter timer resolved the request; the Pending guard absorbs that.
    method OnResult {id stanza} {
        if {![info exists Pending($id)]} return
        set type_ [xsearch $stanza -get @type]
        set to [dict get $Pending($id) to]
        if {$type_ ne "result"} {
            jlog inform "extdisco: $to returned type=$type_; assuming unsupported"
            $self NoServices $id
            return
        }
        set services {}
        xsearch $stanza services service -script svcNode {
            lappend services $svcNode
        }
        if {![llength $services]} {
            $self NoServices $id
            return
        }
        # Restricted services listed without credentials have them asked
        # for, one request each; the list is answered when all are back.
        set index 0
        foreach svc $services {
            if {[$self NeedsCredentials $svc]} {
                dict incr Pending($id) waiting
                $client iq request -type get -to $to \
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

    # Fetch $id got no services from where it asked: from our server, the
    # MUX service is asked next (the file header); from the service, the
    # fetch is answered with none, and the service, which failed us, is
    # looked for again by the next fetch.
    method NoServices {id} {
        if {[dict get $Pending($id) fallback]} {
            set Service ""
            $self Resolve $id
            return
        }
        dict set Pending($id) fallback 1
        $self FindService [mymethod ServiceFound $id]
    }

    method ServiceFound {id jid} {
        if {![info exists Pending($id)]} return
        if {$jid eq ""} {
            $self Resolve $id
            return
        }
        jlog inform "extdisco: the server lists no services; asking $jid"
        dict set Pending($id) to $jid
        $self Ask $id
    }

    # {*}$cmd with the MUX service's JID, "" when there is none.
    method FindService {cmd} {
        if {$Service ne ""} {
            {*}$cmd [if {$Service eq "none"} {string cat ""} else {string cat $Service}]
            return
        }
        if {[$client has search]} {
            # The domain's walk, as far as it went: an empty list may be a
            # walk not done yet, so nothing is kept from it.
            set jid ""
            foreach s [$client search services] {
                set f [dict get $s features]
                if {$NS_MUX in $f && $NS in $f && [$self OurService [dict get $s jid]]} {
                    set jid [dict get $s jid]
                    break
                }
            }
            if {$jid ne ""} { set Service $jid }
            {*}$cmd $jid
            return
        }
        set w [incr Counter]
        set Walks($w) [dict create cmd $cmd left 0 order {} found {}]
        $client disco collect [jid domain [$client cget -jid]] "" \
            [mymethod OnWalkItems $w] [mymethod OnWalkFailed $w] 0
    }

    # Whether $j may be the MUX service whose TURN we take: a service
    # (no localpart, no resource) on our account's domain or one under it.
    # The domain's disco#items may list anything, a JID of another server
    # among them, and the service chosen hands out the relays a call's
    # media goes through and learns when we call: one of another domain
    # is never asked, not even its disco#info.
    method OurService {j} {
        if {[catch {
            set ok [expr {[jid username $j] eq "" && [jid resource $j] eq ""}]
            set d [jid norm [jid domain $j]]
            set mine [jid norm [jid domain [$client cget -jid]]]
        }] || !$ok || $mine eq ""} { return 0 }
        set tail .$mine
        expr {$d eq $mine || ([string length $d] > [string length $tail]
            && [string range $d end-[expr {[string length $tail] - 1}] end] eq $tail)}
    }

    method OnWalkFailed {w args} {
        if {![info exists Walks($w)]} return
        set cmd [dict get $Walks($w) cmd]
        unset Walks($w)
        {*}$cmd ""
    }

    method OnWalkItems {w items} {
        if {![info exists Walks($w)]} return
        set order {}
        foreach it $items {
            set j [dict get $it jid]
            if {[dict get $it node] ne "" || [catch {jid norm $j} j]
                    || ![jid valid $j] || ![$self OurService $j] || $j in $order} continue
            lappend order $j
        }
        set order [lrange $order 0 $MAX_ITEMS-1]
        dict set Walks($w) order $order
        dict set Walks($w) left [llength $order]
        if {![llength $order]} { $self WalkDone $w; return }
        foreach j $order {
            ::tacky::disco::ask $client $j [mymethod OnWalkInfo $w $j]
        }
    }

    method OnWalkInfo {w jid stanza} {
        if {![info exists Walks($w)]} return
        if {[xsearch $stanza -get @type] eq "result"} {
            set f [xsearch $stanza query feature -gather @var]
            if {$NS_MUX in $f && $NS in $f} { dict set Walks($w) found $jid 1 }
        }
        dict incr Walks($w) left -1
        if {[dict get $Walks($w) left] <= 0} { $self WalkDone $w }
    }

    # The walk is done: the first service of the server's order, kept for
    # the session either way.
    method WalkDone {w} {
        set walk $Walks($w)
        unset Walks($w)
        set Service none
        foreach j [dict get $walk order] {
            if {[dict exists $walk found $j]} { set Service $j; break }
        }
        {*}[dict get $walk cmd] [if {$Service eq "none"} {string cat ""} else {string cat $Service}]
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
        # A MUX service that did not answer in time is looked for again.
        if {[dict get $Pending($id) fallback]} { set Service "" }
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
        catch {tacky::clock after cancel [dict get $p timer]}
        set now [tacky::clock microseconds]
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
            jlog inform "extdisco: [dict get $p to] advertised no usable STUN/TURN entries"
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
        # 1024 bytes at most (tacky_media.h): libdatachannel parses each
        # URL with a std::regex whose recursion grows with its length.
        set url "$type_:$userinfo$host:$port$query"
        if {[string length $url] > 1024} { return "" }
        return $url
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
