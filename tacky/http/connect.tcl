# connect.tcl - the connection of one exchange (sourced by http.tcl): the
# dial through tacky::core::net::socket::connect, and for an https URL the
# TLS plug's wrap and the handshake. Every step returns at once and is
# called again from the event loop (the dial's callback, the handshake's
# readable events). Not here: the request and the answer (request.tcl,
# receive.tcl).
#
# The dial. `tacky::core::net::socket::connect HOST PORT -timeout MS
# ?-proxy P? -command CB` is the stream core's (resolve, the RFC 8305 staggered
# attempts, the connect deadline): it answers a token at once and calls CB
# once, from the event loop, with {ok 1 channel CHAN ...} or {ok 0 kind
# resolve|refused|timeout|io|cancelled error TEXT}. The C extension that
# provides it, `tacky::core`, is required here at the first dial, never at
# package load; a build without it (no sockets: the browser worker) ends
# the transfer with "cannot connect to HOST:PORT: no tacky::core::net in
# this build". Its kinds become the transfer's words: `timeout`,
# `cancelled`, and "cannot connect to HOST:PORT: TEXT" for the rest. The
# spec's proxy goes to it as -proxy: every dial of the transfer, each
# redirect's too, then goes through that SOCKS5 proxy, the host named to
# it, and a proxy that cannot get there fails the dial.
#
# The wrap. The handle's -tls command prefix (http.tcl documents the
# contract) is called with the dialled channel and -servername, -cafile,
# -pin, -ignore-until and -ignore-sha256; what it answers is the channel
# from then on. A tacky::core::net::tls channel then has its handshake
# driven here, one flight per readable event, so a refused certificate
# ends the transfer with the verifier's reason and its report in the
# done's `certificate`. Any other plug's channel is taken as ready: its
# library does its handshake inside the first reads and writes, and a
# failure there is a sending or receiving error.
#
# The exception rule. A certificate accepted only by the user's
# time-limited exception (the status's `exception`, a pin not counting)
# may be anyone's on the path, so a request that carries a credential is
# not sent over it: the transfer ends, once the handshake is done and
# before a byte of the request goes out, with EXCEPTION_ONLY. A credential
# is what this exchange would send of the caller's Authorization,
# Proxy-Authorization and Cookie headers (they go to the origin only,
# request.tcl), or a body that is a secret (redirect.tcl's SecretBody: the
# spec's `secret_body`, for a file body too, or a text with an OAuth secret:
# the SSO broker's code exchange, a refresh). It is judged at every exchange,
# so a redirect's as well, and through a proxy as without one. This is
# the XMPP session's rule (session/sasl.tcl, R3), which keeps such a
# stream to channel-bound mechanisms; HTTP has no channel binding, so it
# keeps the credential home. A request without one goes ahead, as a
# stream under an exception still runs. Another plug's channel says
# nothing of how it trusted, so the rule is the tacky::core::net::tls
# channel's only.

# The step that opens the connection of the exchange in progress.
proc ::tacky::http::Dial {t} {
    set u [Get $t cur]
    if {[info commands ::tacky::core::net::socket::connect] eq ""} {
        # A build without the extension, or without its socket command,
        # leaves the command absent and the check below says so.
        catch {package require tacky::core}
    }
    if {[info commands ::tacky::core::net::socket::connect] eq ""} {
        Abort "cannot connect to [HostHeader $u]: no tacky::core::net in this build"
    }
    # A public-only fetch (spec.tcl's `public`): https, no proxy (which
    # would resolve the host where it cannot be judged), and the dial
    # itself refuses every address that is not the public internet's.
    set public [Get $t public]
    if {$public && ![dict get $u https]} {
        Abort "cannot connect to [HostHeader $u]: a public-only fetch is https only"
    }
    if {$public && [Get $t proxy] ne ""} {
        Abort "cannot connect to [HostHeader $u]: a public-only fetch is not made through a proxy"
    }
    # The dial's own deadline is the transfer's (transfer.tcl arms the same
    # one for the whole transfer), so the two never disagree; with no
    # deadline, as near to none as `after` allows.
    set ms [Get $t timeout_ms]
    set ms [expr {$ms > 0 ? min($ms, 0x7fffffff) : 0x7fffffff}]
    if {[catch {
        ::tacky::core::net::socket::connect [dict get $u host] [dict get $u port] \
            -timeout $ms -proxy [Get $t proxy] {*}[expr {$public ? {-public 1} : {}}] \
            -command [list [namespace current]::Step $t Dialed]
    } token]} {
        Abort "cannot connect to [HostHeader $u]: $token"
    }
    Put $t dial $token
    Put $t phase connect
}

# The dial's one answer, RESULT the contract's dict.
proc ::tacky::http::Dialed {t token result} {
    Put $t dial ""
    if {![dict get $result ok]} {
        switch -- [dict get $result kind] {
            timeout   { Abort timeout }
            cancelled { Abort cancelled }
            default   { Abort "cannot connect to [HostHeader [Get $t cur]]: [dict get $result error]" }
        }
    }
    set s [dict get $result channel]
    Put $t sock $s
    ConfigureChannel $s
    if {[dict get [Get $t cur] https]} {
        Wrap $t
    } else {
        SendHead $t
    }
}

# Non-blocking, bytes as they are, and a buffer of one CHUNK.
proc ::tacky::http::ConfigureChannel {s} {
    variable CHUNK
    fconfigure $s -blocking 0 -translation binary -buffering full -buffersize $CHUNK
}

# The TLS plug's wrap of the dialled socket.
proc ::tacky::http::Wrap {t} {
    variable Htls
    # The default plug's package, at the first https dial (the dial above
    # has normally loaded it already); absent, the plug's call fails below
    # like any other plug's.
    catch {package require tacky::core}
    set host [dict get [Get $t cur] host]
    set options [list -servername $host]
    if {[Get $t ca_file] ne ""} { lappend options -cafile [Get $t ca_file] }
    lappend options {*}[TrustOptions [Get $t overrides] $host]
    set plug $Htls([Get $t handle])
    if {[catch {uplevel #0 [list {*}$plug [Get $t sock] {*}$options]} wrapped]} {
        Abort "https: $wrapped"
    }
    Put $t sock $wrapped
    ConfigureChannel $wrapped
    Put $t phase tls
    if {[IsCoreTls $wrapped]} {
        Handshake $t
    } else {
        SendHead $t
    }
}

# Whether CHAN is a tacky::core::net::tls channel (one whose status it
# answers).
proc ::tacky::http::IsCoreTls {chan} {
    expr {[info commands ::tacky::core::net::tls::status] ne ""
        && ![catch {::tacky::core::net::tls::status $chan}]}
}

# One flight of the handshake: the ClientHello from the first call, then one
# answer per readable event, the request once it is done. A refusal raises
# with the reason, which is the transfer's error; a refused certificate's
# report rides on the done.
proc ::tacky::http::Handshake {t} {
    set s [Get $t sock]
    fileevent $s readable {}
    if {[catch {::tacky::core::net::tls::handshake $s} done]} {
        catch {Put $t certificate [dict get [::tacky::core::net::tls::status $s] certificate]}
        Abort $done
    }
    if {$done} {
        if {[ExceptionOnly $s] && [CarriesCredential $t]} {
            variable EXCEPTION_ONLY
            Abort $EXCEPTION_ONLY
        }
        SendHead $t
    } else {
        fileevent $s readable [list [namespace current]::Step $t Handshake]
    }
}

# The -pin, -ignore-until and -ignore-sha256 of the OVERRIDES entry for
# HOST (matched without case), if there is one; nothing for any other host.
proc ::tacky::http::TrustOptions {overrides host} {
    set host [string tolower $host]
    foreach entry $overrides {
        if {![dict exists $entry host] || [string tolower [dict get $entry host]] ne $host} continue
        set options {}
        if {[dict exists $entry sha256] && [dict get $entry sha256] ne ""} {
            lappend options -pin [dict get $entry sha256]
        }
        if {[dict exists $entry ignore_until] && [dict get $entry ignore_until] ne ""} {
            lappend options -ignore-until [dict get $entry ignore_until]
        }
        if {[dict exists $entry ignore_sha256] && [dict get $entry ignore_sha256] ne ""} {
            lappend options -ignore-sha256 [dict get $entry ignore_sha256]
        }
        return $options
    }
    return {}
}

# Whether the certificate of the tacky::core::net::tls channel CHAN, its
# handshake done, passed only by an exception: `exception` and not
# `pinned`, as session/sasl.tcl's Exception reads the stream's link.
proc ::tacky::http::ExceptionOnly {chan} {
    set st [::tacky::core::net::tls::status $chan]
    expr {[dict exists $st exception] && [string is true -strict [dict get $st exception]]
          && !([dict exists $st pinned] && [string is true -strict [dict get $st pinned]])}
}

# Whether the exchange in progress of T would send a credential: one of
# CREDENTIAL_HEADERS among the caller's headers that go to this URL (the
# origin's only), or a body that is a secret.
proc ::tacky::http::CarriesCredential {t} {
    variable CREDENTIAL_HEADERS
    if {[SameOrigin [Get $t origin] [Get $t cur]]} {
        foreach {name value} [Get $t headers] {
            if {[string tolower $name] in $CREDENTIAL_HEADERS} { return 1 }
        }
    }
    expr {[Get $t body_kind] ne "none" && [SecretBody [Get $t secret_body] [Get $t text]]}
}
