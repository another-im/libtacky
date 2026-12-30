# stream.tcl - one connection of a session, over one tacky::core::stream.
#
# The stream core (tacky-core, bound as tacky::core::stream) resolves,
# connects, does TLS and turns the connection into elements; this file is
# what the session does with one dial of it: making the handle and naming
# where it goes, opening the XML stream with the right header, checking the
# server's (RFC 6120 §4.7, or RFC 7395's <open/>), restarting the stream
# after an RFC 6120 SASL success, and handing each inbound element to the
# file whose phase it is. A <stream:error/> ends the connection wherever it
# comes, except the one that is a forwarding address: RFC 6120's
# <see-other-host/> and RFC 7395's <close see-other-uri/> are followed at
# once, under the dial's own rules, a few times in a row at most. An
# XEP-0114 component answers the server's stream id with the SHA-1
# handshake; a bare stream (XEP-0077 registration's shape) hands the
# server's features over and never authenticates.
#
# One handle is one dial. Each gets a generation, and an event of a handle
# whose generation has passed is dropped: a dial abandoned for a redirect, a
# probe that went unanswered or the host's own connect may still say
# something on its way out, and none of it is about the connection the
# session has now. Such a handle is kept only to be destroyed once it says
# it is closed.

package require tacky::crypto

namespace eval ::tacky::xmpp::session::stream {
    namespace path ::tacky::xmpp::session
    variable NS_STREAMS urn:ietf:params:xml:ns:xmpp-streams
    variable NS_STREAM http://etherx.jabber.org/streams
    variable NS_FRAMING urn:ietf:params:xml:ns:xmpp-framing
    variable NS_SM urn:xmpp:sm:3
    variable NS_BIND urn:ietf:params:xml:ns:xmpp-bind
    variable NS_LIMITS urn:xmpp:stream-limits:0
    # XEP-0478: the most one element may take when the features advertise
    # no <limits/>: 256 KiB, the c2s limit Prosody defaults to and
    # ejabberd's shipped configuration sets (64 KiB, ejabberd's
    # documented recommendation, refuses ordinary avatars).
    variable FALLBACK_MAX_BYTES 262144
    # RFC 6120 §4.9.3.19's redirects followed in a row before the next is
    # taken for a loop.
    variable MAX_REDIRECTS 5
    # How long a handle given up politely may take to say it is closed
    # before it is destroyed regardless: the core's own grace for the
    # server's footer is 2 s.
    variable DYING_MS 3000
}

# A new tacky::core::stream for the dial the session has set up (the endpoint in
# `dialled`): its events come to OnStream under this dial's generation.
proc ::tacky::xmpp::session::stream::Dial {S} {
    set gen [expr {[Get $S generation] + 1}]
    Set $S generation $gen
    set h [tacky::core::stream new -command [list ::tacky::xmpp::session::stream::OnStream $S $gen]]
    Set $S stream $h
    Set $S authenticated 0
    Set $S negstate ""
    Set $S heldtrace ""
    iap::Done $S
    if {[catch {tacky::core::stream connect $h [ConnectDict $S]} err]} {
        session::End $S transport "cannot dial: $err"
    }
}

# What tacky::core::stream connect is told: where, how much TLS, and the
# SOCKS5 proxy in front (-proxy, "" or {host port ?username? ?password?}:
# through one the core looks nothing up and names every host to it). A
# component speaks XEP-0114 in the clear; -allow-plain lets a server that
# offers no <starttls/> be spoken to anyway; everything else requires TLS.
proc ::tacky::xmpp::session::stream::ConnectDict {S} {
    set cfg [Get $S config]
    set ep [Get $S dialled]
    set d [dict create domain [dict get $cfg -domain] ca_pem [dict get $cfg -tls-ca-pem] \
        overrides [dict get $cfg -tls-overrides] step_timeout_ms 0 discover_websocket 0 \
        proxy [dict get $cfg -proxy]]
    switch -- [dict get $ep kind] {
        websocket {
            dict set d endpoint websocket
            dict set d url [dict get $ep url]
        }
        starttls - directtls {
            dict set d endpoint tcp
            dict set d host [dict get $ep host]
            dict set d port [dict get $ep port]
            dict set d direct_tls [expr {[dict get $ep kind] eq "directtls"}]
        }
        default {
            dict set d endpoint srv
            dict set d discover_websocket 1
            # XEP-0495 (eyeballs.tcl): the core races each SRV priority's
            # targets.
            if {[dict get $cfg -happy-eyeballs]} { dict set d happy_eyeballs 1 }
        }
    }
    if {[ServerNamed $S]} { dict set d public_only 1 }
    if {[dict get $cfg -mode] eq "client"} {
        # The header the core writes itself (the STARTTLS preamble) names
        # the language too (Header, RFC 6120 §4.7.4).
        if {[dict get $cfg -lang] ne ""} { dict set d lang [dict get $cfg -lang] }
    }
    if {[dict get $cfg -mode] eq "component"} {
        dict set d tls none
    } elseif {[dict get $cfg -allow-plain]} {
        dict set d tls prefer
    } else {
        dict set d tls required
    }
    return $d
}

# Whether this dial goes where the server said rather than where the
# account does (a <see-other-host/>, a <close see-other-uri/>, an <enabled
# location/>) and must stay on the public internet: the core then dials
# none of the target's loopback, private, link-local or unique-local
# addresses (tacky-core's is_public), so a server, or anyone who can write
# a stream error before TLS, cannot point the client at a service on the
# user's own machine or network (audit 2026-12-07 B6). Not when the
# configured endpoint is private itself (a server on the LAN may name its
# neighbour), nor through a proxy, which resolves the name itself.
proc ::tacky::xmpp::session::stream::ServerNamed {S} {
    if {[Get $S redirects] == 0 && ![Get $S at_location 0]} { return 0 }
    set cfg [Get $S config]
    if {[dict get $cfg -proxy] ne ""} { return 0 }
    set ep [dict get $cfg endpoint]
    switch -- [dict get $ep kind] {
        starttls - directtls { set host [dict get $ep host] }
        websocket {
            if {![regexp {^wss?://(?:[^@/]*@)?(\[[^\]]*\]|[^:/?#]*)} [dict get $ep url] -> host]} {
                set host ""
            }
            set host [string trim $host {[]}]
        }
        default { set host [dict get $cfg -domain] }
    }
    return [expr {![PrivateHost $host]}]
}

# Whether HOST, a name or an address literal, is one of the user's own
# network rather than the public internet: an IPv4 literal in 0/8,
# 10/8, 100.64/10, 127/8, 169.254/16, 172.16/12 or 192.168/16, an IPv6 one
# that is ::1, link-local (fe80::/10) or unique-local (fc00::/7), or a name
# DNS keeps local (localhost, a single label, .local, .localhost,
# .home.arpa, .internal, .lan). A public name that resolves to a private
# address is not told apart here.
proc ::tacky::xmpp::session::stream::PrivateHost {host} {
    set h [string tolower [string trimright [string trim $host] .]]
    if {$h eq ""} { return 0 }
    if {[regexp {^(\d+)\.(\d+)\.(\d+)\.(\d+)$} $h -> a b c d]} {
        foreach o [list $a $b $c $d] { if {$o > 255} { return 0 } }
        return [expr {$a == 0 || $a == 10 || $a == 127 || ($a == 100 && ($b & 0xc0) == 64)
            || ($a == 169 && $b == 254) || ($a == 172 && ($b & 0xf0) == 16)
            || ($a == 192 && $b == 168)}]
    }
    if {[string first : $h] >= 0} {
        if {$h in {::1 0:0:0:0:0:0:0:1}} { return 1 }
        set first [lindex [split $h :] 0]
        if {$first eq "" || ![regexp {^[0-9a-f]{1,4}$} $first]} { return 0 }
        scan $first %x w
        return [expr {($w & 0xfe00) == 0xfc00 || ($w & 0xffc0) == 0xfe80}]
    }
    if {[string first . $h] < 0} { return 1 }
    foreach tld {.local .localhost .home.arpa .internal .lan} {
        if {[string match *$tld $h]} { return 1 }
    }
    return 0
}

# Give up the live handle: politely (the footer, the core waiting for the
# server's) or not. Its generation passes, so nothing it says lands; it is
# destroyed when it says it is closed, or after DYING_MS.
proc ::tacky::xmpp::session::stream::Drop {S polite} {
    variable DYING_MS
    set h [Get $S stream]
    Set $S generation [expr {[Get $S generation] + 1}]
    Set $S stream ""
    if {$h eq ""} return
    if {$polite} { console::Footer $S out }
    if {[catch {tacky::core::stream close $h $polite}]} {
        catch {tacky::core::stream destroy $h}
        return
    }
    Set $S dying [linsert [Get $S dying] end $h]
    # The timer is kept so destroy can cancel it with the handle.
    Dset $S bury $h [tacky::clock after $DYING_MS [list ::tacky::xmpp::session::stream::Bury $S $h]]
}

proc ::tacky::xmpp::session::stream::Bury {S h} {
    if {![Exists $S]} return
    # Called by the handle's `closed` as well as by its timer: the timer goes
    # with the entry, or it would outlive what destroy can cancel.
    tacky::clock after cancel [Dget $S bury $h]
    dict unset ::tacky::xmpp::session::State($S) bury $h
    set dying [Get $S dying]
    set i [lsearch -exact $dying $h]
    if {$i < 0} return
    Set $S dying [lreplace $dying $i $i]
    catch {tacky::core::stream destroy $h}
}

# Every event of every handle the session made. An event of a dial that is
# over is dropped, and the handle buried once it is closed.
proc ::tacky::xmpp::session::stream::OnStream {S gen h kind data} {
    if {![Exists $S]} {
        catch {tacky::core::stream destroy $h}
        return
    }
    if {$gen != [Get $S generation] || $h ne [Get $S stream]} {
        if {$kind eq "closed"} { Bury $S $h }
        return
    }
    switch -- $kind {
        open    { OnOpen $S $data }
        header  {
            liveness::Inbound $S
            console::Header $S in $data
            OnHeader $S $data
        }
        element {
            liveness::Inbound $S
            console::Record $S in $data
            Dispatch $S $data
        }
        footer  {
            liveness::Inbound $S
            OnFooter $S $data
        }
        cert    { OnCert $S $data }
        log     {
            # The core's levels in jlog's words.
            set level [dict get $data level]
            set level [expr {[dict exists {error error warn warning info info debug debug} $level]
                ? [dict get {error error warn warning info info debug debug} $level] : "debug"}]
            session::Log $S $level [dict get $data text]
        }
        trace   { OnTrace $S [dict get $data dir] [dict get $data text] }
        closed  {
            set text [dict get $data text]
            if {$text eq ""} { set text "connection closed ([dict get $data reason])" }
            # The core refused a stanza too large to skip (past its 16 MiB
            # ceiling, or a token over 1 MiB): a resumed stream would have
            # the server replay it, and the stream end again, for as long as
            # the session lived (the reader audit of 2026-11-07, M1). The
            # next stream binds afresh; what the server held for this
            # session goes to its offline store and archive.
            if {[dict get $data reason] eq "oversize"} {
                sm::Drop $S
                session::Log $S warning "a stanza too large to read ($text); the next connection does not resume this session"
            }
            session::End $S transport $text
        }
    }
    if {[Exists $S]} { liveness::Settle $S }
}

# What the core said and heard before the host's stream (the STARTTLS
# preamble), for the console. The server's stream header in it is held
# until OPEN says whether the core opened the stream itself, in which case
# the same header comes as HEADER and is shown from there.
proc ::tacky::xmpp::session::stream::OnTrace {S dir text} {
    if {$dir eq "in" && [regexp {^\s*(<\?xml[^>]*\?>)?\s*<stream:stream} $text]} {
        Set $S heldtrace $text
        return
    }
    console::Trace $S $dir $text
}

# The connection is up and secured. The stream is opened now, unless the
# core opened it itself in the clear (TLS preferred, a server with no
# <starttls/>), in which case its header and features are on their way.
proc ::tacky::xmpp::session::stream::OnOpen {S link} {
    if {[Get $S opened]} return
    set held [Get $S heldtrace]
    if {$held ne "" && !([dict exists $link opened] && [dict get $link opened])} {
        console::Trace $S in $held
    }
    Set $S heldtrace ""
    Set $S link $link
    Set $S encrypted [expr {[dict exists $link encrypted] && [dict get $link encrypted] ? 1 : 0}]
    Set $S framed [expr {[dict exists $link transport] && [dict get $link transport] eq "websocket"}]
    sm::Connected $S
    liveness::Connected $S
    Phase $S header
    if {[dict exists $link opened] && [dict get $link opened]} {
        Set $S opened 1
        # The server's header the core read in the clear comes again as
        # HEADER: its trace is not shown twice.
        Set $S heldtrace ""
        return
    }
    Open $S
}

# Write our header: the first after OPEN, or a restart.
proc ::tacky::xmpp::session::stream::Open {S} {
    set h [Get $S stream]
    set attrs [Header $S {}]
    if {[catch {tacky::core::stream open $h $attrs} err]} {
        session::End $S transport "cannot open the stream: $err"
        return
    }
    Set $S opened 1
    console::Header $S out $attrs
    # XEP-0509: the first header of a dial may carry the authentication
    # behind it, before the features are read (pipelining.tcl).
    if {[iap::Wanted $S]} { iap::Pipeline $S }
}

# The header this session opens with: to the domain, version 1.0, from the
# account's bare JID on an encrypted client stream (XEP-0388 servers key
# their offer on it; in the clear, -allow-plain, it is told to nobody on the
# way, RFC 6120 §4.7.1), and the content namespace a component speaks. A component's
# header carries no version (XEP-0114 3.1: it is not an RFC 6120 stream).
# ATTRS are merged over it.
proc ::tacky::xmpp::session::stream::Header {S attrs} {
    set cfg [Get $S config]
    set mode [dict get $cfg -mode]
    set a [dict create to [dict get $cfg -domain]]
    if {$mode ne "component"} {
        dict set a version 1.0
    }
    if {$mode eq "client" && [dict get $cfg -username] ne "" && [Get $S encrypted] eq "1"} {
        dict set a from "[dict get $cfg -username]@[dict get $cfg -domain]"
    }
    dict set a xmlns [expr {$mode eq "component" ? "jabber:component:accept" : "jabber:client"}]
    # RFC 6120 §4.7.4: the language the user reads, so the server's <text/>
    # in a stream or SASL error comes in it (-lang, a BCP 47 tag; none when
    # "", the server's default then). On every header, restarts included.
    set lang [dict get $cfg -lang]
    if {$lang ne "" && $mode ne "component"} { dict set a xml:lang $lang }
    return [dict merge $a $attrs]
}

# RFC 6120 §4.3.3: after a SASL <success/> the stream starts over, and what
# the earlier features said goes with it.
proc ::tacky::xmpp::session::stream::Restart {S} {
    Set $S authenticated 1
    Set $S features {}
    Set $S provisional 0
    Set $S carried {}
    Phase $S header
    Open $S
}

# Where negotiation is, and the host's word for it: authenticating while
# SASL runs, binding through the bind and stream management's setup.
proc ::tacky::xmpp::session::stream::Phase {S phase} {
    Set $S phase $phase
    switch -- $phase {
        sasl     { set word authenticating }
        bind - sm { set word binding }
        default  { return }
    }
    if {$word eq [Get $S negstate]} return
    Set $S negstate $word
    session::SetState $S $word
    session::Log $S verbose "negotiation: $word"
}

# The server's header (R21): the stream element in its namespace (or RFC
# 7395's <open/>), version 1.0 or later, from the domain asked for when it
# names one. A component's server writes neither version nor from.
proc ::tacky::xmpp::session::stream::OnHeader {S node} {
    variable NS_STREAM
    variable NS_FRAMING
    set mode [Get $S mode]
    set tag [dict get $node tag]
    set ns [dict get $node ns]
    set attrs [dict get $node attrs]
    if {[Get $S framed]} {
        set ok [expr {$tag eq "open" && $ns eq $NS_FRAMING}]
    } else {
        set ok [expr {$tag eq "stream" && $ns eq $NS_STREAM}]
    }
    if {!$ok} {
        Fail $S "the server's stream header is <$tag/> in $ns, not a stream"
        return
    }
    Set $S stream_id [dict getdef $attrs id ""]
    if {$mode eq "component"} {
        # XEP-0114 §3: no features; the stream id is the challenge.
        set secret [dict get [Get $S config] -password]
        set digest [binary encode hex [tacky::crypto::digest sha-1 \
            [encoding convertto utf-8 "[Get $S stream_id]$secret"]]]
        Phase $S handshake
        session::Send $S [dict create tag handshake ns jabber:client attrs {} \
            body $digest tail {} children {}]
        return
    }
    set version [dict getdef $attrs version ""]
    set major [lindex [split $version .] 0]
    if {![string is entier -strict [string trim $major]] || [string trim $major] < 1} {
        set shown [if {$version eq ""} {string cat "(none)"} else {string cat $version}]
        Fail $S "the server's stream is version $shown, and this client speaks 1.0"
        return
    }
    if {[dict exists $attrs from]} {
        set from [dict get $attrs from]
        set domain [dict get [Get $S config] -domain]
        if {![string equal -nocase $from $domain]} {
            Fail $S "the server's stream header is from \"$from\", not \"$domain\""
            return
        }
    }
    # A pipelined authentication (XEP-0509) is already under way: its
    # answer, and the features before it, are sasl.tcl's.
    if {[iap::Pipelining $S]} return
    Phase $S features
}

# A negotiation failure: the connection ends as a transport failure.
proc ::tacky::xmpp::session::stream::Fail {S text} {
    session::End $S transport "negotiation failed: $text"
}

# One inbound element, to whichever file's phase it is.
proc ::tacky::xmpp::session::stream::Dispatch {S node} {
    variable NS_STREAM
    set tag [dict get $node tag]
    if {$tag eq "error" && [dict get $node ns] eq $NS_STREAM} {
        StreamError $S $node
        return
    }
    switch -- [Get $S phase] {
        features {
            if {$tag eq "features" && [dict get $node ns] eq $NS_STREAM} {
                OnFeatures $S $node
            }
        }
        handshake { OnHandshake $S $node }
        sasl      { sasl::Handle $S $node }
        bind      { if {![bind::Handle $S $node]} { HoldEarly $S $node } }
        sm        { if {![sm::Handle $S $node]} { HoldEarly $S $node } }
        ready     { OnActive $S $node }
    }
}

# A stanza that came between the RFC 6120 bind and the stream's ready (the
# bind's answer in, XEP-0198's <enabled/> not yet): routed to the full JID
# just bound, before stream management counts, so the server will not send
# it again. Held, and handed to the host once ready (DeliverEarly), not
# counted: the server's h starts after <enabled/>. Bounded: past EARLY_MAX
# the rest is dropped with a line, as before.
namespace eval ::tacky::xmpp::session::stream { variable EARLY_MAX 200 }
proc ::tacky::xmpp::session::stream::HoldEarly {S node} {
    variable EARLY_MAX
    if {[dict get $node tag] ni {message presence iq}
            || [dict get $node ns] ni {"" jabber:client}} return
    set early [Get $S early]
    if {[llength $early] >= $EARLY_MAX} {
        session::Log $S debug "a <[dict get $node tag]/> before the stream was ready dropped (the hold is full)"
        return
    }
    lappend early $node
    Set $S early $early
}

proc ::tacky::xmpp::session::stream::DeliverEarly {S} {
    set early [Get $S early]
    Set $S early {}
    foreach node $early {
        session::Emit $S [dict create type stanza h [sm::Delivered $S] node $node]
    }
}

# The server's <stream:features/>: TLS is the core's, so what is left is
# the bare stream's hand-over, then the sign-in before authentication and
# the resume or the bind after it.
proc ::tacky::xmpp::session::stream::OnFeatures {S node} {
    variable NS_SM
    variable NS_BIND
    Set $S features $node
    Set $S provisional 0
    Limits $S $node
    if {[Get $S mode] eq "bare"} {
        # Registration and friends: the host drives the stream from here,
        # and reads the features itself, right after Ready.
        session::Ready $S 0
        if {[Get $S ready]} { Deliver $S $node }
        return
    }
    if {![Get $S authenticated]} {
        iap::Learn $S $node
        # sasl::Begin says `authenticating` itself once it has a mechanism:
        # a policy that refuses every one never says it.
        if {![sasl::Begin $S $node]} {
            # Neither SASL nor SASL2 before authentication: a server (or
            # whoever is in its place) skipping to <bind/> gets no bound
            # session without a proof of identity.
            Fail $S "no SASL mechanisms offered"
        }
        return
    }
    csi::Learn $S
    set kids [dict get $node children]
    set sm 0
    set bind 0
    foreach c $kids {
        if {[dict get $c tag] eq "sm" && [dict get $c ns] eq $NS_SM} { set sm 1 }
        if {[dict get $c tag] eq "bind" && [dict get $c ns] eq $NS_BIND} { set bind 1 }
    }
    # Resume before binding: if it works there is no roster to fetch and no
    # history to catch up. Here (RFC 6120 SASL, or SASL2 whose offer had no
    # room for it inline) it goes after the server has proved itself; over
    # SASL2 it goes inline in the <authenticate/>, before any proof (sasl.tcl
    # Authenticate2, XEP-0388 §2.6.1). Neither leaks a credential: a server
    # resumes only for the account just authenticated (ejabberd looks the
    # session up under the authenticated user; Prosody refuses another
    # user's), so the id and h let whoever terminates TLS on the way learn
    # that this device resumes that session and how far it read, and replay
    # them nowhere without signing in as the account.
    if {$sm && [sm::Resumable $S]} {
        sm::Begin $S
        return
    }
    if {$bind} {
        Phase $S bind
        bind::Begin $S $node
        return
    }
    Fail $S "no usable stream features offered"
}

# XEP-0478: the <max-bytes/> of the <limits/> in these features, or
# FALLBACK_MAX_BYTES when they advertise none (or a value that is no
# positive count), is from now on the most one element may take on this
# stream: the core refuses a longer one at `send`, nothing written, which
# the session's `send` hands its caller as the error it is (ARG), rather
# than the server ending the stream with policy-violation. `max_bytes`
# keeps it for this stream; session.tcl's Ready copies it to `held_max`,
# what `send` checks a stanza held while no stream is ready against, so
# a limit advertised before authentication on a stream that never got
# that far is not kept past it.
# Each set of features replaces the last, so the one in force once signed
# in is the post-authentication set's (after a SASL2 sign-in that announces
# none, the set it began with). A component's stream has no features and
# never comes here: it keeps the core's own bound alone. `idle-seconds` is
# not read: the keepalive watches what is read, not what is written, so it
# has nothing to fit the server's idle rule to.
proc ::tacky::xmpp::session::stream::Limits {S node} {
    variable NS_LIMITS
    variable FALLBACK_MAX_BYTES
    set max ""
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "limits" || [dict get $c ns] ne $NS_LIMITS} continue
        foreach l [dict get $c children] {
            if {[dict get $l tag] ne "max-bytes" || [dict get $l ns] ne $NS_LIMITS} continue
            set v [string trim [dict get $l body]]
            if {[regexp {^[0-9]+$} $v] && $v > 0} {
                # Past the core's own bound (1 MiB) the number says nothing
                # more: clamped, it stays a count the binding takes.
                set max [expr {min($v, 1048576)}]
            }
        }
    }
    if {$max eq ""} {
        set max $FALLBACK_MAX_BYTES
        set said "none advertised, $max assumed"
    } else {
        set said "the server takes $max"
    }
    # Set on every set of features: each dial's handle starts with none.
    if {[catch {tacky::core::stream limit [Get $S stream] $max} err]} {
        session::Log $S debug "stream limit not set: $err"
    }
    if {$max != [Get $S max_bytes]} {
        session::Log $S verbose "stream limits (XEP-0478): $said bytes in one element"
    }
    Set $S max_bytes $max
    # Features after Ready (Bind 2's stand-in replaced) are a signed-in
    # stream's: held stanzas meet them too.
    if {[Get $S ready]} { Set $S held_max $max }
}

proc ::tacky::xmpp::session::stream::OnHandshake {S node} {
    variable NS_STREAM
    set tag [dict get $node tag]
    if {$tag eq "handshake"} {
        Set $S authenticated 1
        session::Ready $S 0
        return
    }
    # Some servers announce features to components too; they carry nothing
    # a component negotiates.
    if {$tag eq "features" && [dict get $node ns] eq $NS_STREAM} return
    Fail $S "unexpected <$tag/> during component handshake"
}

# A ready stream: the server's own features (which replace the Bind 2 list
# that stood in for them), stream management's traffic, the keepalive's
# own answer, the answer to a ping that confirms sends without stream
# management, and every stanza for the host.
proc ::tacky::xmpp::session::stream::OnActive {S node} {
    variable NS_STREAM
    if {[Get $S mode] eq "client" && [dict get $node tag] eq "features"
        && [dict get $node ns] eq $NS_STREAM} {
        # They replace the Bind 2 list that stood in for them; a CSI word
        # held meanwhile keeps its delay, as the Rust session's did, and
        # goes then only if these offer CSI (csi::Due). What they say of
        # CSI holds for the resumes of this session too (csi::Learn).
        Set $S features $node
        Set $S provisional 0
        Limits $S $node
        csi::Learn $S
        if {[info commands ::tacky::xmpp::session::bind::Features] ne ""} { bind::Features $S $node }
        # The ready event carried what stood in for them; the host hears
        # the server's own as they come.
        session::Emit $S [dict create type features features [session::Features $S]]
        return
    }
    if {[sm::Handle $S $node]} return
    if {[liveness::Routed $S $node]} {
        sm::Skipped $S $node
        return
    }
    if {[liveness::PingAnswer $S $node]} return
    if {[sm::PingAnswer $S $node]} return
    Deliver $S $node
}

# One stanza for the host, with the h it answers `handled` with: one count
# across every session (sm.tcl's base_h).
proc ::tacky::xmpp::session::stream::Deliver {S node} {
    if {[dict get $node tag] in {message presence iq}} {
        # A stub the core hands back for a stanza it refused over a parser
        # cap (a <refused xmlns='https://ns.another.im/refused/0'/> child, the core's
        # new_stream reader): the stanza's name, its attributes and the
        # cap, with no tree built. Counted for XEP-0198 so that the server
        # does not resend it (sm::Skipped), noted once, and dropped. Ending
        # the stream on an over-cap stanza, as before, looped every device
        # of the account (the server replays it on resume, and offline
        # storage, MAM and carbons bring it back at every login): the reader
        # audit of 2026-11-07, H1. A sender who writes the marker into a
        # stanza of its own only has that stanza dropped.
        # An iq's answer so refused is an answer all the same: the request
        # fails with it (RefusedAnswer) rather than wait for its timeout.
        set cap [Refused $node]
        if {$cap ne "" && [dict get $node tag] eq "iq"
                && [dict getdef $node attrs type ""] in {result error}} {
            session::Log $S debug "an over-cap answer from \"[dict getdef $node attrs from ""]\" (parser cap: $cap): the request it answers fails"
            set node [RefusedAnswer $node]
            set cap ""
        }
        if {$cap ne ""} {
            if {[Get $S mode] eq "client"} { sm::Skipped $S $node }
            set from [if {[dict exists $node attrs]} {dict getdef [dict get $node attrs] from ""}]
            session::Log $S debug "dropped an over-cap <[dict get $node tag]/> from \"$from\" (parser cap: $cap); counted for stream management, not delivered"
            return
        }
        if {[Get $S mode] eq "client"} { sm::Count $S $node }
    }
    session::Emit $S [dict create type stanza h [sm::Delivered $S] node $node]
}

# The cap a stub stanza was refused over (its <refused/> child's `cap`), or
# "" when NODE is an ordinary stanza. https://ns.another.im/refused/0 is the core's own
# (tacky-core stream/xml.rs NS_REFUSED).
proc ::tacky::xmpp::session::stream::Refused {node} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq "refused" && [dict get $c ns] eq "https://ns.another.im/refused/0"} {
            return [if {[dict exists $c attrs]} {dict getdef [dict get $c attrs] cap "?"} else {string cat "?"}]
        }
    }
    return ""
}

# The stub of an iq's answer as an error answer to the same request: of type
# wait, nothing being known of what it said. A device list too large to read
# is no empty one, on which a chat could go on without encryption.
proc ::tacky::xmpp::session::stream::RefusedAnswer {node} {
    set ns [dict get $node ns]
    set inner [dict create ns urn:ietf:params:xml:ns:xmpp-stanzas body "" tail "" attrs {} children {}]
    dict set node attrs type error
    dict set node children [list [dict create tag error ns $ns body "" tail "" attrs {type wait} \
        children [list [dict merge {tag resource-constraint} $inner] \
            [dict merge $inner {tag text body "the answer was too large to read"}]]]]
    return $node
}

# A <stream:error/>: fatal, unless it is a forwarding address.
proc ::tacky::xmpp::session::stream::StreamError {S node} {
    variable NS_STREAMS
    set condition ""
    set text ""
    foreach c [dict get $node children] {
        set tag [dict get $c tag]
        if {$tag eq "see-other-host" && [dict get $c ns] eq $NS_STREAMS} {
            Redirect $S [string trim [dict get $c body]] 0
            return
        }
        if {$tag eq "text"} {
            if {[string trim [dict get $c body]] ne ""} { set text [dict get $c body] }
        } elseif {$condition eq ""} {
            set condition $tag
        }
    }
    if {$condition eq ""} { set condition undefined-condition }
    set reason "stream error: $condition"
    if {$text ne ""} { append reason ": $text" }
    # Over a stanza of ours: what it was is not written again on the next
    # stream (sm.tcl StreamError), and the redial backs off when the next
    # stream ends the same way soon after its bind (liveness.tcl Ended).
    if {[Get $S ready] && [sm::StanzaCondition $condition $text]} {
        session::Offending $S $condition $reason
    }
    Set $S serr $condition
    # Replaced: the server dropped this session for the stream that took
    # its place, so its resume id is dead and the next dial binds afresh
    # rather than spend a round trip on <failed/>.
    if {$condition eq "conflict"} { sm::Drop $S }
    # <conflict/> is the server closing this stream because another took its
    # place (the same resource bound elsewhere, or a server's cap on
    # sessions kicking the oldest): a transport end like any stream error,
    # under the backoff and the streak, and after a few within minutes the
    # end (liveness.tcl Ended, CONFLICT_MAX). Until 2026-11-20 it was an
    # auth end the host answered with a new resource and an instant redial,
    # which against a cap on sessions kicked another device each time, for
    # ever. A bind refused with <conflict/> (bind.tcl) asks the
    # host for another resource, and so does the first such end within the
    # window (liveness.tcl Ended, session.tcl's resource_replaced):
    # the servers that kick the old stream never refuse the bind, so two
    # devices on one resource would otherwise replace each other until the
    # third strike. A component's conflict (the
    # server still holding its old stream) stays the auth end it was: the
    # component layer redials it under its own count (component.tcl Ended).
    set kind [expr {$condition eq "conflict" && [Get $S mode] eq "component" ? "auth" : "transport"}]
    session::End $S $kind $reason $condition
}

# The server closed its stream: RFC 7395's <close/> may name where to go.
proc ::tacky::xmpp::session::stream::OnFooter {S node} {
    if {$node ne "" && [dict exists $node attrs see-other-uri]} {
        Redirect $S [dict get $node attrs see-other-uri] 1
        return
    }
    console::Footer $S in
    # RFC 6120 4.4: the server's footer is answered with ours (End's
    # polite drop writes it, then waits a moment for the server's EOF).
    Set $S polite_end 1
    session::End $S transport "stream closed by the server"
}

proc ::tacky::xmpp::session::stream::OnCert {S report} {
    # A cluster node the <enabled location/> named, its certificate refused:
    # no question for the user, the usual endpoint is dialled next (session.tcl
    # End), as for any failed dial there.
    if {[Get $S at_location 0]} {
        session::Log $S info "the certificate of the <enabled location/> [dict getdef $report host ""] is not trusted ([dict getdef $report reason ""]): not asking, dialling the usual endpoint"
        return
    }
    set ev [dict create type certificate_untrusted]
    foreach k {host reason sha256 subject issuer not_before not_after detail} {
        dict set ev $k [dict getdef $report $k ""]
    }
    session::Emit $S $ev
}

# -- redirects (R19) -------------------------------------------------------------

# The server sent this connection elsewhere: RFC 6120's <see-other-host/>
# (`uri` 0) or RFC 7395's <close see-other-uri/>. Followed at once, up to
# MAX_REDIRECTS in a row, under the rules of the dial it replaces: the same
# domain in the header and on the certificate, STARTTLS stays STARTTLS,
# direct TLS stays direct, wss:// never becomes ws://, and a certificate
# exception's rules hold on every stream it leads to. The resume id is
# kept: the session was never reached.
proc ::tacky::xmpp::session::stream::Redirect {S to uri} {
    variable MAX_REDIRECTS
    set condition [expr {$uri ? "" : "see-other-host"}]
    if {$uri} {
        set next [RedirectUri $to [Get $S encrypted]]
    } elseif {[Get $S framed]} {
        set next [list error "a WebSocket stream is redirected with see-other-uri, not see-other-host"]
    } else {
        set next [RedirectHost [Get $S dialled] $to]
    }
    lassign $next ok what
    if {$ok ne "ok"} {
        session::End $S transport \
            "the server redirected the connection to \"$to\", which is not followed: $what" $condition
        return
    }
    set n [Get $S redirects]
    if {$n >= $MAX_REDIRECTS} {
        session::End $S transport "the server redirected the connection [expr {$n + 1}] times\
            in a row; the last, to \"$to\", is not followed" $condition
        return
    }
    incr n
    Set $S redirects $n
    # A stream whose certificate was accepted only by an exception hands
    # that on: whoever held the excepted key could otherwise send the
    # session to a host of its own with a certificate that verifies, and
    # have the password or token the exception keeps back (sasl.tcl
    # Exception). Cleared by the next dial of the configured endpoint.
    if {[sasl::Exception $S]} { Set $S excepted_origin 1 }
    # The same for a pin (sasl.tcl's certificate-pin rule).
    if {[sasl::Pinned $S]} { Set $S pinned_origin 1 }
    session::Log $S info "the server redirects the connection to [session::EndpointText $what]:\
        redialling there ($n of at most $MAX_REDIRECTS)"
    Set $S redirect $what
    session::Dial $S
}

# The endpoint a <see-other-host/> names, read against the one it replaces:
# `host`, `host:port` or `[v6]:port`. A direct TLS endpoint keeps its kind
# and its port unless one is named; a STARTTLS one, or a domain looked up,
# goes to STARTTLS on 5222 unless one is named (RFC 6120 §4.9.3.19).
proc ::tacky::xmpp::session::stream::RedirectHost {current to} {
    lassign [SplitHostPort $to] ok host port
    if {$ok ne "ok"} { return [list error $host] }
    set kind [expr {$current eq "" ? "srv" : [dict get $current kind]}]
    switch -- $kind {
        directtls {
            if {$port eq ""} { set port [dict get $current port] }
            return [list ok [dict create kind directtls host $host port $port]]
        }
        websocket { return [list error "a WebSocket endpoint is redirected with see-other-uri"] }
        default {
            if {$port eq ""} { set port 5222 }
            return [list ok [dict create kind starttls host $host port $port]]
        }
    }
}

proc ::tacky::xmpp::session::stream::SplitHostPort {s} {
    set s [string trim $s]
    set port ""
    if {[string index $s 0] eq "\["} {
        set close [string first "\]" $s]
        if {$close < 0} { return [list error "an IPv6 literal without its closing bracket"] }
        set host [string range $s 1 [expr {$close - 1}]]
        if {![regexp {^[0-9A-Fa-f:.]+$} $host] || [string first : $host] < 0} {
            return [list error "\"$host\" is not an IPv6 address"]
        }
        set after [string range $s [expr {$close + 1}] end]
        if {$after ne ""} {
            if {[string index $after 0] ne ":"} { return [list error "text after the IPv6 literal"] }
            set port [string range $after 1 end]
        }
        set bracketed 1
    } else {
        set parts [split $s :]
        if {[llength $parts] > 2} { return [list error "an IPv6 literal must be in brackets"] }
        set host [lindex $parts 0]
        if {[llength $parts] == 2} { set port [lindex $parts 1] }
        set bracketed 0
    }
    if {$host eq "" || [string length $host] > 253
        || (!$bracketed && ![regexp {^[A-Za-z0-9._-]+$} $host])} {
        return [list error "\"$host\" is not a host name"]
    }
    if {$port ne ""} {
        if {![regexp {^[0-9]+$} $port] || $port < 1 || $port > 65535} {
            return [list error "\"$port\" is not a port"]
        }
        set port [expr {$port + 0}]
    }
    return [list ok $host $port]
}

# The endpoint a <close see-other-uri/> names (RFC 7395 §3.6.1): a ws:// or
# wss:// URI, and from an encrypted stream only wss://.
proc ::tacky::xmpp::session::stream::RedirectUri {to encrypted} {
    set to [string trim $to]
    set secure [string match wss://* $to]
    if {!$secure && ![string match ws://* $to]} {
        return [list error "not a ws:// or wss:// URI"]
    }
    if {$encrypted && !$secure} {
        return [list error "it would move an encrypted stream to an unencrypted one"]
    }
    if {[regexp {[\s\x00-\x1f\x7f]} $to]} {
        return [list error "the URI has spaces or control characters in it"]
    }
    return [list ok [dict create kind websocket url $to]]
}
