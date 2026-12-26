# fakepeer.tcl - an in-process XMPP peer for driving the `tackycore` connection
# extension and the `conn` type above it, with no network and nothing external.
#
# The Tcl twin of the Rust session's fakepeer.rs (until 2026-10-07): it listens on a
# loopback port and plays the server side of exactly what the client
# negotiates -- stream headers, SCRAM-SHA-256 verified for real (tcllib
# sha256, 4096 PBKDF2 iterations, the floor the client holds a server to),
# resource binding,
# XEP-0198 enable / resume / <r/> / <a/> -- then hands stanzas both ways to the
# test. One connection at a time. No TLS (it never offers <starttls/>) and no
# PLAIN (the client refuses PLAIN in the clear).
#
#   fakepeer create ::peer ?-username me? ?-password secret? ?-domain example.test?
#                          ?-offer-sm 1? ?-answer-r 1? ?-refuse-enable 0?
#                          ?-refuse-resume 0? ?-features {XML...}?
#                          ?-post-features {XML...}?
#   $peer port                       the loopback port to dial
#   $peer send TYPE ?-attr val ...? ?script?
#                                    build a message, presence or iq with the
#                                    `j` DSL (the script runs in the caller's
#                                    frame, as with `j` itself) and send it;
#                                    returns the node
#   $peer send-xml XML               write to the client verbatim, for wire-level
#                                    cases `j` cannot spell (tail text, entities)
#   $peer ack H                      send <a h='H'/>
#   $peer request-ack                send <r/>
#   $peer drop ?lost?                cut the TCP connection, keeping SM state so
#                                    the client can resume; the count of client
#                                    stanzas handled is lowered by `lost` first
#   $peer close                      </stream:stream> and close
#   $peer wait TYPE ?timeoutMs?      the next recorded event of TYPE (glob), or ""
#   $peer forget                     skip everything recorded so far, so the next
#                                    wait only sees what happens from now on
#   $peer events                     everything recorded so far
#   $peer send-stanza XML            write a stanza verbatim, counted toward
#                                    the server's outbound h like `send`
#   $peer sid                        the current SM session id ("" before
#                                    <enabled/>); $peer sent-count and
#                                    $peer handled-count read the two counters
#   $peer drop-after-write ?lost?    cut the connection right after the next
#                                    byte goes out (a mid-stanza loss)
#   $peer footers                    how many streams the client ended with its
#                                    own footer (a polite close)
#
# The server side of XEP-0198 that the suites did not need until the chaos
# harness (chaospeer.tcl), all opt-in:
#   -replay 1                keep every stanza sent under SM until the client's
#                            <a h='N'/> covers it, and on <resume h='H'/> send
#                            the ones past H again (§6). Records {resume H PREVID}
#                            and {replayed N}.
#   -resume-h-command cmd    {*}$cmd resumed|failed HONEST -> the h to write on
#                            <resumed/> or <failed/>, or "" to leave it off
#                            (a server that lies, or one that says nothing)
#   -on-stanza cmd           {*}$cmd NODE HANDLED after every client stanza the
#                            active stream counted (a peer that answers iqs, or
#                            drops the socket on the Nth stanza)
#   -on-write cmd            {*}$cmd XML -> the bytes actually written, "" for
#                            none (a peer that holds, truncates or corrupts)
#   -refuse-dials N          close the next N accepted connections before a
#                            byte is exchanged; each is recorded as
#                            {refused MS} with the clock
#
# What the Tcl session negotiates since the session moved out of Rust
# (tacky/xmpp/session/, the stream-core design of 2026-10-07), all opt-in and
# off by default, so a suite that names none of it gets the peer it had:
#   -password-mechanisms L   the password mechanisms listed, in place of
#                            SCRAM-SHA-256 (and -PLUS first under -tls with a
#                            binding): PLAIN, SCRAM-SHA-1, SCRAM-SHA-1-PLUS ...
#                            each played for real
#   -iterations N -salt S    the SCRAM count (4096) and salt
#   -tls 0|1                 the stream is encrypted (the relay's, or what the
#                            test told the mock stream): -PLUS is offered when
#                            -bindings has bytes for it, and PLAIN is played
#   -bindings DICT           {exporter BYTES end-point BYTES tls12-exporter
#                            BYTES}: this end's channel-binding bytes, which a
#                            -PLUS c= and an HT-*-EXPR/-ENDP proof must match
#                            (-EXPR takes the TLS 1.2 exporter when it is all
#                            there is)
#   -relay 0|1               behind the stream core's relay (--peer): every
#                            connection starts with its line naming the TLS
#                            version and the binding bytes, which set -tls and
#                            -bindings; recorded as {relay LINE}
#   -channel-binding-types L the XEP-0440 types named beside the mechanisms;
#                            "absent" names none; "auto" (the default) names
#                            those -bindings has (tls-exporter, then
#                            tls-server-end-point) when SASL2 is offered with
#                            -PLUS, as XEP-0440 has a SASL2 server do, and
#                            none otherwise
#   -ssdp 0|1                send XEP-0474's h= in the SCRAM server-first;
#                            -ssdp-offer L hashes that list instead of the one
#                            offered (a server that saw another offer)
#   -tdp V                   send XEP-0515's t=V in the SCRAM server-first:
#                            "" (the default) sends none, "auto" the version
#                            of the relay's line (0304 or 0303), or 0304 when
#                            not behind the relay; anything else as it is;
#                            -tdp-stripped 1 sends the server-first without
#                            it while signing the one with it (somebody on
#                            the path took t= out)
#   -offer-sasl2 0|1         XEP-0388 beside the RFC 6120 list, with XEP-0386
#                            Bind 2 (carbons and, with -offer-sm, XEP-0198
#                            inside it) and inline resume, as ejabberd 26
#                            offers it; the <success/> binds or resumes and
#                            nothing restarts
#   -offer-bind2 0|1         with -offer-sasl2, Bind 2 at all (1)
#   -offer-csi-inline 0|1    urn:xmpp:csi:0 among Bind 2's inline features
#   -features-after-bound 0|1  Prosody's shape: <stream:features/> of the
#                            bound session's own right behind a <success/>
#                            that bound or resumed (-post-features and a
#                            roster-versioning <ver/>, no <bind/>, no <sm/>)
#   -offer-fast 0|1          XEP-0484 HT-SHA-256-NONE, -EXPR and -ENDP under
#                            <fast/>, a token on <request-token/>, token logins
#                            checked against what was issued
#   -fast-tokens L           tokens taken as issued already: a token alone
#                            (any HT mechanism may present it), or {TOKEN
#                            MECHANISM}, which only that one may
#   -rotate-tokens 0|1       every token login gets a new token, the old one
#                            forgotten; with -rotate-keeps-current 1,
#                            ejabberd's mod_auth_fast instead: a current and a
#                            next token, the current one good until the next
#                            has been used once, a login with the current one
#                            replacing the next
#   -refuse-tokens-with C    refuse every token login with condition C
#   -offer-upgrades L        XEP-0480 upgrades offered (UPGR-SCRAM-SHA-256 ...);
#                            a SCRAM login asking for one gets <continue/>, the
#                            salt, and <success/> for the right salted password
#   -offer-oauth L           OAUTHBEARER and/or X-OAUTH2 (XEP-0493) in both lists
#   -oauth-tokens L          the access tokens it accepts; an unknown one under
#                            OAUTHBEARER gets RFC 7628's error challenge naming
#                            fpeer::OAUTH_DISCOVERY_URL
#   -bind-as JID             bind this bare JID instead of the account's
#   -refuse-bind C           refuse the RFC 6120 bind with stanza error C
#   $peer tokens             the FAST tokens it would accept now
#
#   fakepeer_link H PEER ?LINK?    connect a tests/client/mock_stream.tcl handle
#                            to the peer over loopback: what the session writes
#                            goes to the peer as XML, what the peer writes comes
#                            back as the mock's header, element and footer
#                            events; LINK is the `open` link (encrypted ...)
#
# Recorded events, each a list starting with its type:
#   connected | authenticated | {ready RESUMED} | {stanza NODE} | {ack H SID}
#   | {ack-requested H} | closed | {resume H PREVID} | {replayed N}
#   | {refused MS} | {auth MECHANISM} | {sasl2 DICT} | {scram BINDING}
#   | {oauth MECHANISM TOKEN AUTHZID} | {token-issued TOKEN}
#   | {upgraded TASK OK} | {bind RESOURCE}
# {sasl2 DICT} has mechanism user_agent_id software device bind bind_tag
# sm_inline carbons_inline csi_inline resume (the previd or "") fast count
# invalidate request_token upgrades; {scram BINDING} names the channel binding
# the -PLUS c= carried ("" for none).
package provide tacky::fakepeer 0.1
package require tacky::core::type
package require sha256
package require tacky::xmpp
# The XML a server has to speak. It was lib/xmpprw's (now tacky/xmpp's node.tcl, and
# without it) until the client side
# stopped handling XML at all; the peer is not the client (xmlpeer.tcl).
package require tacky::xmlpeer
# The peer answers a client's footer from this interpreter's event loop
# (OnFooter), and the core's `finish`, which a session's destroy runs within
# CLOSE_WAIT_MS, blocks without turning it: the answer could never come in
# time, and every session these suites destroyed waited out the whole second
# (86 of them, 64 s, 2026-11-04). The client's own footer is written at once
# all the same, so `footers` counts it. The suites of the wait itself
# (test_session_stream, test_quit_close) load no peer.
package require tacky::xmpp::session
set ::tacky::xmpp::session::CLOSE_WAIT_MS 50
# xsearch is xmpp's now (tacky/xmpp/base/xsearch.tcl), so a test that drives the
# core without backend (tests/tcl/test_session.tcl) gets it from the
# `package require tacky::xmpp` above, with no backend involved.

tacky::type fakepeer {
    option -username -default me
    option -password -default secret
    option -domain -default example.test
    option -offer-sm -default 1
    option -answer-r -default 1
    option -refuse-enable -default 0
    # Answer a <resume/> for a session it remembers with <failed h='N'/>, N
    # being how many client stanzas the old stream handled: a server whose
    # window expired but that still says where it got to (XEP-0198 §5).
    # The session is forgotten, so the client binds afresh.
    option -refuse-resume -default 0
    option -features -default {}
    # Extra feature XML offered *after* authentication, beside <bind/> and
    # <sm/>: where a server puts <csi xmlns='urn:xmpp:csi:0'/>. What the
    # client answers with (<inactive/>, say) is recorded as a stanza event
    # like anything else, and not counted toward h.
    option -post-features -default {}
    # Accept an XEP-0114 component whose <handshake> is SHA-1("peer" + this);
    # "" refuses components. The header it answers is the client one (the
    # component ignores features), as the Rust fake peer does.
    option -component-secret -default ""
    # A stream error condition every component handshake is refused with,
    # whatever its secret ("" accepts the right secret): a server that
    # still holds the component's old stream says `conflict`.
    option -refuse-handshake-with -default ""
    # The server side of XEP-0198 and the fault hooks; see the header.
    option -replay -default 0
    option -resume-h-command -default ""
    option -on-stanza -default ""
    option -on-write -default ""
    option -refuse-dials -default 0
    # The session's own negotiation (header); all off by default.
    option -password-mechanisms -default ""
    option -iterations -default 4096
    option -salt -default "fixed-salt-for-tests"
    option -tls -default 0
    option -bindings -default {}
    option -channel-binding-types -default auto
    option -ssdp -default 0
    option -ssdp-offer -default ""
    option -tdp -default ""
    option -tdp-stripped -default 0
    option -offer-sasl2 -default 0
    option -offer-bind2 -default 1
    option -offer-csi-inline -default 0
    option -features-after-bound -default 0
    option -offer-fast -default 0
    option -fast-tokens -default {}
    option -rotate-tokens -default 0
    option -rotate-keeps-current -default 0
    option -refuse-tokens-with -default ""
    option -offer-upgrades -default {}
    option -offer-oauth -default {}
    option -oauth-tokens -default {}
    option -bind-as -default ""
    option -refuse-bind -default ""
    # Behind the stream core's relay (tacky-core/examples/
    # stream_relay.rs --peer): each connection starts with the relay's line
    # naming the channel, whose bytes become -bindings and -tls.
    option -relay -default 0

    variable Listener ""
    variable Chan ""
    variable Phase start
    variable Events {}
    variable Cursor 0
    variable Tick 0
    variable Sessions      ;# sid -> {handled H sent S queue Q}, for resumption
    variable Sid ""
    variable Footers 0
    variable Handled 0
    variable SmOn 0
    variable NextSid 1
    # Our own outbound count under SM, and with -replay the stanzas the
    # client has not acknowledged yet, as {n xml} oldest first.
    variable Sent 0
    variable OutQueue {}
    # -1, or the `lost` to drop with right after the next write.
    variable DropAfterWrite -1
    # The h in the last <a/> we sent: what the client may rightly consider
    # delivered.
    variable LastSentAck -1
    # SCRAM state
    variable ClientFirstBare ""
    variable ServerFirst ""
    variable Nonce ""
    variable Gs2 ""
    # The TLS version the relay's line named, as XEP-0515 writes it.
    variable RelayTls 0304
    variable ScramMech ""
    # The mechanism list each offer carried, for XEP-0474's hash.
    variable Offered {}
    # The SASL2 request under way: {resume {PREVID H}|"" bind 0|1 sm_inline
    # 0|1 request_token M upgrades L}, and the proof its success carries.
    variable Req {}
    variable Proof ""
    # FAST: the tokens accepted, the next number, ejabberd's current/next.
    variable Tokens {}
    # token -> the HT-SHA-256-* mechanism it was issued for, "" for one taken
    # as issued (-fast-tokens) without naming it, which any mechanism the
    # peer can bind may present.
    variable TokenMech {}
    variable NextToken 1
    variable FastPair {}

    constructor {args} {
        $self configurelist $args
        foreach entry $options(-fast-tokens) {
            lassign $entry token mech
            lappend Tokens $token
            dict set TokenMech $token $mech
        }
        array set Sessions {}
        set Listener [socket -server [mymethod Accept] -myaddr 127.0.0.1 0]
    }

    destructor {
        catch {close $Listener}
        $self Teardown
    }

    method port {} {
        return [lindex [fconfigure $Listener -sockname] 2]
    }

    method events {} { return $Events }

    method forget {} { set Cursor [llength $Events] }
    method footers {} { return $Footers }

    method Record {ev} {
        lappend Events $ev
        set Tick 1
    }

    # The next event of a type, skipping others, within timeoutMs. Returns ""
    # when none arrives.
    method wait {kind {timeout 5000}} {
        set end [expr {[clock milliseconds] + $timeout}]
        while 1 {
            set rest [lrange $Events $Cursor end]
            set idx [lsearch -glob -index 0 $rest $kind]
            if {$idx >= 0} {
                set Cursor [expr {$Cursor + $idx + 1}]
                return [lindex $rest $idx]
            }
            set left [expr {$end - [clock milliseconds]}]
            if {$left <= 0} { return "" }
            set tid [after [expr {min($left, 50)}] [list set [myvar Tick] 0]]
            vwait [myvar Tick]
            after cancel $tid
        }
    }

    # -- connection lifecycle ------------------------------------------------

    method Accept {chan addr port} {
        if {$options(-refuse-dials) > 0} {
            incr options(-refuse-dials) -1
            catch {close $chan}
            $self Record [list refused [clock milliseconds]]
            return
        }
        if {$Chan ne ""} {
            # A second connection while the first is still open: a client
            # that reconnected before we noticed the old socket die. The
            # session is kept for it to resume (XEP-0198 §5 lets a resume
            # replace a connection the server still thinks is alive).
            $self SaveSession
            $self Teardown
            $self Record closed
        }
        set Chan $chan
        set Phase start
        set Sid ""
        set Handled 0
        set SmOn 0
        set Sent 0
        set OutQueue {}
        set DropAfterWrite -1
        set LastSentAck -1
        if {$options(-relay)} { $self RelayLine $chan }
        fconfigure $chan -blocking 0 -buffering none -encoding utf-8 -translation lf
        $self NewReader
        $self Record connected
    }

    method NewReader {} {
        ::jab::cancelRead $Chan
        ::jab::readChannel $Chan \
            -command [mymethod OnStanza] \
            -header-command [mymethod OnHeader] \
            -footer-command [mymethod OnFooter] \
            -error-command [mymethod OnError]
    }

    method Write {xml} {
        if {$Chan eq ""} return
        if {$options(-on-write) ne ""} {
            set xml [{*}$options(-on-write) $xml]
            if {$xml eq ""} return
        }
        catch {puts -nonewline $Chan $xml}
        if {$DropAfterWrite >= 0} {
            set lost $DropAfterWrite
            set DropAfterWrite -1
            catch {flush $Chan}
            $self drop $lost
        }
    }

    # Cut the connection right after the next write, keeping the session:
    # what a link that dies mid-stanza looks like from the client.
    method drop-after-write {{lost 0}} { set DropAfterWrite $lost }

    method sid {} { return $Sid }
    method sent-count {} { return $Sent }
    method handled-count {} { return $Handled }

    # A stanza going out on an SM stream counts toward our h, and with
    # -replay is kept until the client acknowledges it (XEP-0198 §6).
    #
    # With no connection a session the last drop saved is hibernated
    # (XEP-0198 §5): the stanza is counted and queued there, where a resume
    # finds it, rather than in the live counters the next Accept resets.
    method WriteStanza {xml} {
        if {$Chan eq "" && $Sid ne "" && [info exists Sessions($Sid)]} {
            set Sent [expr {([dict get $Sessions($Sid) sent] + 1) & 0xFFFFFFFF}]
            dict set Sessions($Sid) sent $Sent
            if {$options(-replay)} { dict lappend Sessions($Sid) queue [list $Sent $xml] }
            return
        }
        if {$SmOn} {
            set Sent [expr {($Sent + 1) & 0xFFFFFFFF}]
            if {$options(-replay)} { lappend OutQueue [list $Sent $xml] }
        }
        $self Write $xml
    }

    method send-stanza {xml} { $self WriteStanza $xml }

    method Header {} {
        return "<?xml version='1.0'?><stream:stream from='$options(-domain)' id='peer'\
            version='1.0' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>"
    }

    method Teardown {} {
        if {$Chan eq ""} return
        ::jab::cancelRead $Chan
        catch {close $Chan}
        set Chan ""
    }

    method SaveSession {{lost 0}} {
        if {$Sid ne ""} {
            set Sessions($Sid) [dict create \
                handled [expr {($Handled - $lost) & 0xFFFFFFFF}] \
                sent $Sent queue $OutQueue]
        }
    }

    # The three stanza kinds XMPP has, built the way the modules build them.
    method send {kind args} {
        if {$kind ni {message presence iq}} {
            error "send: expected message, presence or iq, got \"$kind\""
        }
        set node [uplevel 1 [list j $kind {*}$args]]
        $self WriteStanza [jwrite $node]
        return $node
    }

    method send-xml {xml} { $self Write $xml }

    method ack {h} {
        set LastSentAck $h
        $self Write "<a xmlns='urn:xmpp:sm:3' h='$h'/>"
    }

    method last-sent-ack {} { return $LastSentAck }

    method request-ack {} { $self Write "<r xmlns='urn:xmpp:sm:3'/>" }

    method drop {{lost 0}} {
        $self SaveSession $lost
        $self Teardown
        $self Record closed
    }

    method close {} {
        $self Write "</stream:stream>"
        $self Teardown
        $self Record closed
    }

    # -- inbound -------------------------------------------------------------

    method OnHeader {node} {
        switch -- $Phase {
            start {
                set feats $options(-features)
                set mechs [concat [$self PasswordMechanisms] $options(-offer-oauth)]
                set Offered $mechs
                set m ""
                foreach x $mechs { append m "<mechanism>$x</mechanism>" }
                append feats "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>$m</mechanisms>"
                append feats [$self CbTypesXml]
                if {$options(-offer-sasl2)} { append feats [$self Sasl2Offer] }
                $self Write "[$self Header]<stream:features>$feats</stream:features>"
                set Phase preauth
            }
            authdone {
                $self Write "[$self Header][$self PostAuthFeatures]"
                set Phase postauth
            }
        }
    }

    # relay transport=tcp|websocket tls=TLSv1.3|TLSv1.2|- exporter=HEX|-
    # tls12-exporter=HEX|- end-point=HEX|-
    method RelayLine {chan} {
        fconfigure $chan -blocking 0 -translation lf -encoding iso8859-1
        set end [expr {[clock milliseconds] + 10000}]
        while {[gets $chan line] < 0} {
            if {[eof $chan] || [clock milliseconds] > $end} {
                error "fakepeer: no relay line within 10 s"
            }
            after 5
        }
        set b [dict create]
        set tls 0
        foreach part [lrange [split [string trim $line]] 1 end] {
            lassign [split $part =] k v
            if {$k eq "tls"} {
                set tls [expr {$v ne "-"}]
                set RelayTls [dict get {TLSv1.3 0304 TLSv1.2 0303 - ""} $v]
            }
            if {$k in {exporter tls12-exporter end-point} && $v ne "-"} {
                dict set b $k [binary decode hex $v]
            }
        }
        set options(-bindings) $b
        set options(-tls) $tls
        $self Record [list relay $line]
    }

    method PostAuthFeatures {} {
        set sm ""
        if {$options(-offer-sm)} { set sm "<sm xmlns='urn:xmpp:sm:3'/>" }
        return "<stream:features><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>$sm$options(-post-features)</stream:features>"
    }

    # The password mechanisms listed: the test's, or SCRAM-SHA-256 with its
    # -PLUS first where there is a channel to bind.
    method PasswordMechanisms {} {
        if {$options(-password-mechanisms) ne ""} { return $options(-password-mechanisms) }
        if {[$self Plus]} { return {SCRAM-SHA-256-PLUS SCRAM-SHA-256} }
        return SCRAM-SHA-256
    }

    method Plus {} {
        return [expr {$options(-tls) && [dict size $options(-bindings)] > 0}]
    }

    # The types named: the test's, or for "auto" the ones a SASL2 server
    # offering -PLUS must name.
    method CbTypes {} {
        set t $options(-channel-binding-types)
        if {$t ne "auto"} { return $t }
        if {!$options(-offer-sasl2) || [lsearch -glob [$self PasswordMechanisms] *-PLUS] < 0} { return absent }
        set t {}
        if {[dict exists $options(-bindings) exporter]} { lappend t tls-exporter }
        if {[dict exists $options(-bindings) end-point]} { lappend t tls-server-end-point }
        return $t
    }

    method CbTypesXml {} {
        set types [$self CbTypes]
        if {$types eq "absent"} { return "" }
        set x "<sasl-channel-binding xmlns='urn:xmpp:sasl-cb:0'>"
        foreach t $types { append x "<channel-binding type='$t'/>" }
        return "$x</sasl-channel-binding>"
    }

    # The SASL2 offer, in the shape ejabberd 26 sends.
    method Sasl2Offer {} {
        set m ""
        foreach x [concat [$self PasswordMechanisms] $options(-offer-oauth)] {
            append m "<mechanism>$x</mechanism>"
        }
        foreach u $options(-offer-upgrades) {
            append m "<upgrade xmlns='urn:xmpp:sasl:upgrade:0'>$u</upgrade>"
        }
        set inline ""
        if {$options(-offer-bind2)} {
            set f "<feature var='urn:xmpp:carbons:2'/>"
            if {$options(-offer-sm)} { append f "<feature var='urn:xmpp:sm:3'/>" }
            if {$options(-offer-csi-inline)} { append f "<feature var='urn:xmpp:csi:0'/>" }
            append inline "<bind xmlns='urn:xmpp:bind:0'><inline>$f</inline></bind>"
        }
        if {$options(-offer-sm)} { append inline "<sm xmlns='urn:xmpp:sm:3'/>" }
        if {$options(-offer-fast)} {
            append inline "<fast xmlns='urn:xmpp:fast:0'><mechanism>HT-SHA-256-NONE</mechanism>\
                <mechanism>HT-SHA-256-EXPR</mechanism><mechanism>HT-SHA-256-ENDP</mechanism></fast>"
        }
        return "<authentication xmlns='urn:xmpp:sasl:2'>$m<inline>$inline</inline></authentication>"
    }

    method OnFooter {args} {
        # The client closed politely: answer in kind. The session is over.
        incr Footers
        $self Write "</stream:stream>"
        $self Teardown
        $self Record closed
    }

    method OnError {msg} {
        # EOF or reset without a footer: keep the session for resumption, as
        # a server does.
        $self SaveSession
        $self Teardown
        $self Record closed
    }

    method OnStanza {node} {
        set tag [dict get $node tag]
        set ns [dict get $node ns]
        switch -- $Phase {
            preauth {
                if {$tag eq "auth" && $ns eq "urn:ietf:params:xml:ns:xmpp-sasl"} {
                    $self OnAuth $node
                    return
                }
                if {$tag eq "authenticate" && $ns eq "urn:xmpp:sasl:2" && $options(-offer-sasl2)} {
                    $self OnAuthenticate $node
                    return
                }
                if {$tag eq "handshake"} {
                    package require sha1
                    set want [::sha1::sha1 -hex "peer$options(-component-secret)"]
                    if {$options(-refuse-handshake-with) eq "" && $options(-component-secret) ne ""
                            && [dict get $node body] eq $want} {
                        $self Write "<handshake/>"
                        set Phase active
                        $self Record authenticated
                        $self Record {ready 0}
                    } else {
                        set refusal [expr {$options(-refuse-handshake-with) ne ""
                            ? $options(-refuse-handshake-with) : "not-authorized"}]
                        $self Write "<stream:error><$refusal\
                            xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error></stream:stream>"
                        $self Teardown
                        $self Record closed
                    }
                    return
                }
                # Bare mode: the client drives from here.
                $self CountAndRecord $node
            }
            scramfinal {
                if {$tag eq "response"} { $self OnResponse $node }
            }
            oautherror {
                # RFC 7628 §3.2.3: the client's ^A, and the failure the
                # challenge announced.
                if {$tag eq "response"} {
                    # Only a lone ^A answers RFC 7628's error report.
                    set cond [expr {[binary decode base64 [dict get $node body]] eq "\x01" ? "not-authorized" : "malformed-request"}]
                    $self Failure $cond $ns
                }
            }
            sasl2scram {
                if {$tag eq "response"} { $self OnResponse2 $node }
            }
            sasl2task {
                if {$tag eq "next"} {
                    $self Write "<task-data xmlns='urn:xmpp:sasl:2'><salt xmlns='urn:xmpp:scram-upgrade:0'\
                        iterations='4096'>[binary encode base64 upgrade-salt]</salt></task-data>"
                } elseif {$tag eq "task-data"} {
                    $self OnTaskData $node
                }
            }
            postauth {
                if {$tag eq "resume" && $ns eq "urn:xmpp:sm:3"} {
                    set previd [dict get $node attrs previd]
                    set clientH [expr {[dict exists $node attrs h] ? [dict get $node attrs h] : 0}]
                    $self Record [list resume $clientH $previd]
                    if {[info exists Sessions($previd)] && $options(-refuse-resume)} {
                        set h [dict get $Sessions($previd) handled]
                        unset Sessions($previd)
                        set hAttr [$self ResumeH failed $h]
                        $self Write "<failed xmlns='urn:xmpp:sm:3'$hAttr>\
                            <item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>"
                    } elseif {[info exists Sessions($previd)]} {
                        set saved $Sessions($previd)
                        unset Sessions($previd)
                        set Handled [dict get $saved handled]
                        set Sent [dict get $saved sent]
                        set OutQueue [dict get $saved queue]
                        set Sid $previd
                        set SmOn 1
                        set LastSentAck $Handled
                        $self Write "<resumed xmlns='urn:xmpp:sm:3' previd='$previd'[$self ResumeH resumed $Handled]/>"
                        set Phase active
                        $self Record {ready 1}
                        if {$options(-replay)} { $self Replay $clientH }
                    } else {
                        $self Write "<failed xmlns='urn:xmpp:sm:3'>\
                            <item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>"
                    }
                } elseif {$tag eq "iq"} {
                    set res [xsearch $node bind resource -get body]
                    $self Record [list bind $res]
                    if {$res eq ""} { set res peer-res }
                    set id [xsearch $node -get @id]
                    if {$options(-refuse-bind) ne ""} {
                        # The request echoed before the error, as ejabberd does.
                        $self Write "<iq type='error' id='$id'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'>\
                            <resource>$res</resource></bind><error type='cancel'><$options(-refuse-bind)\
                            xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
                        return
                    }
                    $self Write "<iq type='result' id='$id'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'>\
                        <jid>[$self Bare]/$res</jid></bind></iq>"
                    if {$options(-offer-sm)} {
                        set Phase bound
                    } else {
                        set Phase active
                        $self Record {ready 0}
                    }
                }
            }
            bound - active {
                if {$ns eq "urn:xmpp:sm:3"} {
                    switch -- $tag {
                        enable {
                            if {$options(-refuse-enable)} {
                                $self Write "<failed xmlns='urn:xmpp:sm:3'/>"
                            } else {
                                set Sid sid-[incr NextSid]
                                set Handled 0
                                set SmOn 1
                                $self Write "<enabled xmlns='urn:xmpp:sm:3' id='$Sid' resume='true'/>"
                            }
                            set Phase active
                            $self Record {ready 0}
                        }
                        r {
                            if {$options(-answer-r)} {
                                $self ack $Handled
                            }
                            $self Record [list ack-requested $Handled]
                        }
                        a {
                            set h [dict get $node attrs h]
                            $self Prune $h
                            # The session id rides along (third element):
                            # which count an h belongs to, once a stream has
                            # been bound afresh and counts from zero again.
                            $self Record [list ack $h $Sid]
                        }
                    }
                    return
                }
                $self CountAndRecord $node
            }
        }
    }

    method CountAndRecord {node} {
        if {[dict get $node tag] in {message presence iq}} {
            set Handled [expr {($Handled + 1) & 0xFFFFFFFF}]
        }
        $self Record [list stanza $node]
        if {$options(-on-stanza) ne ""} {
            {*}$options(-on-stanza) $node $Handled
        }
    }

    # -- the server side of XEP-0198 §4.10 and §6 -----------------------------

    # The h attribute for <resumed/> or <failed/>: the truth, unless
    # -resume-h-command says otherwise.
    method ResumeH {kind honest} {
        set h $honest
        if {$options(-resume-h-command) ne ""} {
            set h [{*}$options(-resume-h-command) $kind $honest]
        }
        if {$h eq ""} { return "" }
        return " h='$h'"
    }

    # The client acknowledged everything up to h: let go of it. The queue is
    # in sequence order, so it is a prefix that goes.
    method Prune {h} {
        set i 0
        foreach entry $OutQueue {
            if {[expr {($h - [lindex $entry 0]) & 0xFFFFFFFF}] >= 0x80000000} break
            incr i
        }
        if {$i > 0} { set OutQueue [lrange $OutQueue $i end] }
    }

    # After <resumed/>: everything the client's own h did not cover goes out
    # again, in order, and stays queued until it is acknowledged.
    method Replay {clientH} {
        $self Prune $clientH
        set n 0
        foreach entry $OutQueue {
            $self Write [lindex $entry 1]
            incr n
        }
        # And ask where the client got to, as a server does after a replay
        # (§6): without it the client has no reason to answer until the next
        # stanza's <r/>.
        if {$n > 0} { $self request-ack }
        $self Record [list replayed $n]
    }

    # -- SASL, server side ----------------------------------------------------

    method Bare {} {
        if {$options(-bind-as) ne ""} { return $options(-bind-as) }
        return $options(-username)@$options(-domain)
    }

    method tokens {} { return $Tokens }

    method Failure {{cond not-authorized} {ns urn:ietf:params:xml:ns:xmpp-sasl}} {
        if {$ns eq "urn:xmpp:sasl:2"} {
            $self Write "<failure xmlns='urn:xmpp:sasl:2'><$cond xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/></failure>"
        } else {
            $self Write "<failure xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><$cond/></failure>"
        }
        set Phase preauth
    }

    method OnAuth {node} {
        set mech [dict get $node attrs mechanism]
        $self Record [list auth $mech]
        set initial [binary decode base64 [dict get $node body]]
        set ns urn:ietf:params:xml:ns:xmpp-sasl
        if {$mech in $options(-offer-oauth)} {
            switch -- [$self CheckOAuth $mech $initial] {
                ok        { $self Rfc6120Success "" }
                challenge {
                    $self Write "<challenge xmlns='$ns'>[$self OAuthChallenge]</challenge>"
                    set Phase oautherror
                }
                default   { $self Failure }
            }
            return
        }
        if {$mech ni [$self PasswordMechanisms]} {
            $self Failure invalid-mechanism
            return
        }
        if {$mech eq "PLAIN"} {
            if {[$self CheckPlain $initial]} { $self Rfc6120Success "" } else { $self Failure }
            return
        }
        set first [$self ScramFirst $mech $initial]
        if {$first eq ""} { $self Failure; return }
        $self Write "<challenge xmlns='$ns'>[binary encode base64 $first]</challenge>"
        set Phase scramfinal
    }

    method OnResponse {node} {
        set v [$self ScramFinal [binary decode base64 [dict get $node body]]]
        if {$v eq ""} { $self Failure; return }
        $self Rfc6120Success "v=[binary encode base64 $v]"
    }

    method Rfc6120Success {data} {
        set body [expr {$data eq "" ? "" : [binary encode base64 $data]}]
        $self Write "<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>$body</success>"
        $self Record authenticated
        # The client restarts the stream: a fresh parser for a fresh document.
        set Phase authdone
        $self NewReader
    }

    method CheckPlain {initial} {
        set parts [split [encoding convertfrom utf-8 $initial] \x00]
        return [expr {[llength $parts] == 3 && [lindex $parts 1] eq $options(-username)
                      && [lindex $parts 2] eq $options(-password)}]
    }

    # An OAuth initial response read the way Prosody (OAUTHBEARER) and
    # ejabberd (X-OAUTH2) read it: ok, challenge (an unknown OAUTHBEARER
    # token) or refused.
    method CheckOAuth {mech initial} {
        set text [encoding convertfrom utf-8 $initial]
        if {$mech eq "OAUTHBEARER"} {
            if {![regexp {^n,(?:a=([^,]*))?,\x01(.*)\x01\x01$} $text -> authzid kv]} { return refused }
            set token ""
            foreach p [split $kv \x01] {
                if {[string match auth=Bearer* $p]} { set token [string range $p 12 end] }
            }
        } else {
            set parts [split $text \x00]
            set authzid [lindex $parts 1]
            set token [lindex $parts 2]
            if {$authzid ne $options(-username)} { return refused }
        }
        $self Record [list oauth $mech $token $authzid]
        if {$token ne "" && $token in $options(-oauth-tokens)} { return ok }
        if {$mech eq "OAUTHBEARER"} { return challenge }
        return refused
    }

    method OAuthChallenge {} {
        return [binary encode base64 "{\"status\":\"invalid_token\",\"openid-configuration\":\"$::fpeer::OAUTH_DISCOVERY_URL\"}"]
    }

    # The binding bytes for a channel-binding type, "" when this end has none.
    method CbData {cbtype} {
        if {$cbtype ni {tls-exporter tls-server-end-point}} { return "" }
        set key [dict get {tls-exporter exporter tls-server-end-point end-point} $cbtype]
        if {[dict exists $options(-bindings) $key]} { return [dict get $options(-bindings) $key] }
        return ""
    }

    # SCRAM's server-first for the client-first INITIAL under MECH, "" when it
    # is refused: a -PLUS header naming a binding this end lacks, `y` from a
    # client that was offered -PLUS (a stripped list), another user.
    method ScramFirst {mech initial} {
        set first [encoding convertfrom utf-8 $initial]
        if {![regexp {^((n|y|p=([^,]+)),[^,]*,)(.*)$} $first -> gs2 flag cbtype bare]} { return "" }
        set plus [string match *-PLUS $mech]
        if {$plus} {
            if {![string match p=* $flag] || [$self CbData $cbtype] eq ""} { return "" }
        } elseif {[string match p=* $flag]} {
            return ""
        } elseif {$flag eq "y" && [lsearch -glob [$self PasswordMechanisms] *-PLUS] >= 0} {
            return ""
        }
        set user ""; set cnonce ""
        foreach part [split $bare ,] {
            if {[string match n=* $part]} { set user [string map {=2C , =3D =} [string range $part 2 end]] }
            if {[string match r=* $part]} { set cnonce [string range $part 2 end] }
        }
        if {$user ne $options(-username) || $cnonce eq ""} { return "" }
        set Gs2 $gs2
        set ScramMech $mech
        set Nonce ${cnonce}peer-nonce-0123456789
        set ClientFirstBare $bare
        set ServerFirst "r=$Nonce,s=[binary encode base64 $options(-salt)],i=$options(-iterations)"
        if {$options(-ssdp)} {
            set list [expr {$options(-ssdp-offer) ne "" ? $options(-ssdp-offer) : $Offered}]
            append ServerFirst ",h=[binary encode base64 [fpeer::SsdpHash $mech $list [$self CbTypes]]]"
        }
        if {$options(-tdp) ne ""} {
            # Not through expr, which would read 0304 as the number 304.
            set t ",t=$options(-tdp)"
            if {$options(-tdp) eq "auto"} { set t ",t=$RelayTls" }
            append ServerFirst $t
            if {$options(-tdp-stripped)} {
                return [encoding convertto utf-8 [string map [list $t ""] $ServerFirst]]
            }
        }
        return [encoding convertto utf-8 $ServerFirst]
    }

    # The client-final checked: the binding in c=, the nonce, the proof. The
    # server signature on success, "" on refusal.
    method ScramFinal {bytes} {
        set final [encoding convertfrom utf-8 $bytes]
        set idx [string last ",p=" $final]
        if {$idx < 0} { return "" }
        set withoutProof [string range $final 0 [expr {$idx - 1}]]
        set proof [binary decode base64 [string range $final [expr {$idx + 3}] end]]
        set c ""; set r ""
        foreach part [split $withoutProof ,] {
            if {[string match c=* $part]} { set c [binary decode base64 [string range $part 2 end]] }
            if {[string match r=* $part]} { set r [string range $part 2 end] }
        }
        if {$r ne $Nonce} { return "" }
        set binding ""
        if {[regexp {^p=([^,]+),} $Gs2 -> binding]} {
            set want "[encoding convertto utf-8 $Gs2][$self CbData $binding]"
        } else {
            set want [encoding convertto utf-8 $Gs2]
        }
        if {$c ne $want} { return "" }
        set hash [expr {[string match SCRAM-SHA-1* $ScramMech] ? "sha-1" : "sha-256"}]
        set len [expr {$hash eq "sha-1" ? 20 : 32}]
        set salted [fpeer::Pbkdf2 $hash [encoding convertto utf-8 $options(-password)] \
            $options(-salt) $options(-iterations) $len]
        set clientKey [fpeer::Hmac $hash $salted "Client Key"]
        set storedKey [fpeer::Digest $hash $clientKey]
        set authMessage [encoding convertto utf-8 "$ClientFirstBare,$ServerFirst,$withoutProof"]
        set clientSig [fpeer::Hmac $hash $storedKey $authMessage]
        binary scan $clientKey cu* a
        binary scan $clientSig cu* b
        set expected [binary format cu* [lmap x $a y $b {expr {$x ^ $y}}]]
        if {$expected ne $proof} { return "" }
        $self Record [list scram $binding]
        set serverKey [fpeer::Hmac $hash $salted "Server Key"]
        return [fpeer::Hmac $hash $serverKey $authMessage]
    }

    # -- XEP-0388 SASL2, server side -------------------------------------------

    method OnAuthenticate {node} {
        set mech [dict get $node attrs mechanism]
        set ua [fpeer::Child $node user-agent urn:xmpp:sasl:2]
        set bind [fpeer::Child $node bind urn:xmpp:bind:0]
        set resume [fpeer::Child $node resume urn:xmpp:sm:3]
        set fast [fpeer::Child $node fast urn:xmpp:fast:0]
        set rt [fpeer::Child $node request-token urn:xmpp:fast:0]
        set upgrades {}
        foreach u [dict get $node children] {
            if {[dict get $u tag] eq "upgrade" && [dict get $u ns] eq "urn:xmpp:sasl:upgrade:0"
                    && [string trim [dict get $u body]] in $options(-offer-upgrades)} {
                lappend upgrades [string trim [dict get $u body]]
            }
        }
        set csi ""
        if {$bind ne ""} {
            foreach c [dict get $bind children] {
                if {[dict get $c ns] eq "urn:xmpp:csi:0"} { set csi [dict get $c tag] }
            }
        }
        set Req [dict create \
            mechanism $mech \
            user_agent_id [fpeer::Attr $ua id] \
            software [fpeer::Body [fpeer::Child $ua software urn:xmpp:sasl:2]] \
            device [fpeer::Body [fpeer::Child $ua device urn:xmpp:sasl:2]] \
            bind [expr {$bind ne ""}] \
            bind_tag [fpeer::Body [fpeer::Child $bind tag urn:xmpp:bind:0]] \
            sm_inline [expr {[fpeer::Child $bind enable urn:xmpp:sm:3] ne ""}] \
            carbons_inline [expr {[fpeer::Child $bind enable urn:xmpp:carbons:2] ne ""}] \
            csi_inline $csi \
            resume [fpeer::Attr $resume previd] \
            resume_h [fpeer::Attr $resume h] \
            fast [expr {$fast ne ""}] \
            count [fpeer::Attr $fast count] \
            invalidate [fpeer::Attr $fast invalidate] \
            request_token [fpeer::Attr $rt mechanism] \
            upgrades $upgrades]
        $self Record [list sasl2 $Req]
        set initial ""
        set ir [fpeer::Child $node initial-response urn:xmpp:sasl:2]
        if {$ir ne ""} { set initial [binary decode base64 [dict get $ir body]] }
        set ns urn:xmpp:sasl:2
        if {$mech in $options(-offer-oauth)} {
            switch -- [$self CheckOAuth $mech $initial] {
                ok        { $self Finish2 "" }
                challenge {
                    $self Write "<challenge xmlns='$ns'>[$self OAuthChallenge]</challenge>"
                    set Phase oautherror
                }
                default   { $self Failure not-authorized $ns }
            }
            return
        }
        if {[string match HT-SHA-256-* $mech] && $options(-offer-fast)} {
            $self OnToken $mech $initial
            return
        }
        if {$mech ni [$self PasswordMechanisms]} {
            $self Failure invalid-mechanism $ns
            return
        }
        if {$mech eq "PLAIN"} {
            if {[$self CheckPlain $initial]} { $self Finish2 "" } else { $self Failure not-authorized $ns }
            return
        }
        set first [$self ScramFirst $mech $initial]
        if {$first eq ""} { $self Failure not-authorized $ns; return }
        $self Write "<challenge xmlns='$ns'>[binary encode base64 $first]</challenge>"
        set Phase sasl2scram
    }

    method OnResponse2 {node} {
        set sig [$self ScramFinal [binary decode base64 [dict get $node body]]]
        if {$sig eq ""} { $self Failure not-authorized urn:xmpp:sasl:2; return }
        set v "v=[binary encode base64 $sig]"
        if {[llength [dict get $Req upgrades]]} {
            # XEP-0480: the proof now, the task next.
            set Proof $v
            $self Write "<continue xmlns='urn:xmpp:sasl:2'><additional-data>[binary encode base64 $v]</additional-data>\
                <tasks><task>[lindex [dict get $Req upgrades] 0]</task></tasks></continue>"
            set Phase sasl2task
            return
        }
        $self Finish2 $v
    }

    method OnTaskData {node} {
        set task [lindex [dict get $Req upgrades] 0]
        set got [fpeer::Body [fpeer::Child $node hash urn:xmpp:scram-upgrade:0]]
        set hash [expr {$task eq "UPGR-SCRAM-SHA-1" ? "sha-1" : "sha-256"}]
        set len [expr {$hash eq "sha-1" ? 20 : 32}]
        set want [binary encode base64 [fpeer::Pbkdf2 $hash [encoding convertto utf-8 $options(-password)] \
            upgrade-salt 4096 $len]]
        set ok [expr {$got eq $want}]
        $self Record [list upgraded $task $ok]
        if {$ok} {
            # The proof was in the <continue/>: nothing more to give.
            $self Finish2 ""
        } else {
            $self Failure malformed-request urn:xmpp:sasl:2
        }
    }

    # An HT-SHA-256-* login: the token that gives this proof under this
    # end's binding, answered with the responder proof for it.
    method OnToken {mech initial} {
        set ns urn:xmpp:sasl:2
        if {$options(-refuse-tokens-with) ne ""} {
            $self Failure $options(-refuse-tokens-with) $ns
            return
        }
        switch -- $mech {
            HT-SHA-256-NONE { set cb "" ; set ok 1 }
            HT-SHA-256-EXPR {
                set cb [$self CbData tls-exporter]
                if {$cb eq "" && [dict exists $options(-bindings) tls12-exporter]} {
                    set cb [dict get $options(-bindings) tls12-exporter]
                }
                set ok [expr {$cb ne ""}]
            }
            HT-SHA-256-ENDP { set cb [$self CbData tls-server-end-point] ; set ok [expr {$cb ne ""}] }
            default { set ok 0 }
        }
        set i [string first \x00 $initial]
        set user [encoding convertfrom utf-8 [string range $initial 0 [expr {$i - 1}]]]
        set proof [string range $initial [expr {$i + 1}] end]
        set matched ""
        if {$ok && $i > 0 && $user eq $options(-username)} {
            foreach t $Tokens {
                # A token is presented under the mechanism it was issued for:
                # its binding is part of what it proves.
                set issuedFor [expr {[dict exists $TokenMech $t] ? [dict get $TokenMech $t] : ""}]
                if {$issuedFor ne "" && $issuedFor ne $mech} continue
                if {[fpeer::Hmac sha-256 [encoding convertto utf-8 $t] "Initiator$cb"] eq $proof} {
                    set matched $t
                    break
                }
            }
        }
        if {$matched eq ""} { $self Failure not-authorized $ns; return }
        # XEP-0484 §3.3: the count is a positive integer.
        set count [dict get $Req count]
        if {[dict get $Req fast] && ($count eq "" || ![string is entier -strict $count] || $count < 1)} {
            $self Failure malformed-request $ns
            return
        }
        if {$options(-rotate-tokens) && $options(-rotate-keeps-current)} {
            # ejabberd's mod_auth_fast: the next one used retires the current;
            # the current one used again replaces the next.
            if {[llength $FastPair]} {
                lassign $FastPair cur nxt
                if {$nxt eq $matched} {
                    set Tokens [lsearch -all -inline -exact -not $Tokens $cur]
                    set cur $matched
                } else {
                    set Tokens [lsearch -all -inline -exact -not $Tokens $nxt]
                }
            } else {
                set cur $matched
            }
            set FastPair [list $cur fast-token-$NextToken]
            if {[dict get $Req request_token] eq ""} { dict set Req request_token $mech }
        } elseif {$options(-rotate-tokens)} {
            set Tokens [lsearch -all -inline -exact -not $Tokens $matched]
            if {[dict get $Req request_token] eq ""} { dict set Req request_token $mech }
        }
        $self Finish2 [fpeer::Hmac sha-256 [encoding convertto utf-8 $matched] "Responder$cb"]
    }

    # The <success/> for an authenticated client: the resume, else the bind,
    # the token asked for, and what follows -- nothing (bound or resumed),
    # Prosody's features (-features-after-bound), or the post-authentication
    # features on the same stream when nothing was bound.
    method Finish2 {data} {
        $self Record authenticated
        set inner ""
        set resumed 0
        set previd [dict get $Req resume]
        if {$previd ne ""} {
            if {[info exists Sessions($previd)] && !$options(-refuse-resume)} {
                set saved $Sessions($previd)
                unset Sessions($previd)
                set Handled [dict get $saved handled]
                set Sent [dict get $saved sent]
                set OutQueue [dict get $saved queue]
                set Sid $previd
                set SmOn 1
                set LastSentAck $Handled
                $self Record [list resume [dict get $Req resume_h] $previd]
                append inner "<resumed xmlns='urn:xmpp:sm:3' previd='$previd'[$self ResumeH resumed $Handled]/>"
                set resumed 1
            } elseif {[info exists Sessions($previd)]} {
                set h [dict get $Sessions($previd) handled]
                unset Sessions($previd)
                append inner "<failed xmlns='urn:xmpp:sm:3'[$self ResumeH failed $h]><item-not-found\
                    xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>"
            } else {
                append inner "<failed xmlns='urn:xmpp:sm:3'><item-not-found\
                    xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>"
            }
        }
        set bound 0
        if {$resumed} {
            set authz "[$self Bare]/peer-res"
        } elseif {[dict get $Req bind]} {
            set b ""
            if {[dict get $Req sm_inline] && $options(-offer-sm)} {
                if {$options(-refuse-enable)} {
                    append b "<failed xmlns='urn:xmpp:sm:3'/>"
                } else {
                    set Sid sid-[incr NextSid]
                    set Handled 0
                    set Sent 0
                    set OutQueue {}
                    set SmOn 1
                    append b "<enabled xmlns='urn:xmpp:sm:3' id='$Sid' resume='true'/>"
                }
            }
            append inner "<bound xmlns='urn:xmpp:bind:0'>$b</bound>"
            set bound 1
            set authz "[$self Bare]/peer-res"
        } else {
            set authz [$self Bare]
        }
        set body "<additional-data>[binary encode base64 $data]</additional-data>"
        append body "<authorization-identifier>$authz</authorization-identifier>$inner"
        set mech [dict get $Req request_token]
        # Only under a mechanism the offer lists, and recorded with it.
        if {$mech in {HT-SHA-256-NONE HT-SHA-256-EXPR HT-SHA-256-ENDP} && $options(-offer-fast)} {
            set token fast-token-$NextToken
            incr NextToken
            lappend Tokens $token
            dict set TokenMech $token $mech
            $self Record [list token-issued $token]
            append body "<token xmlns='urn:xmpp:fast:0' token='$token' expiry='2036-01-01T00:00:00Z'/>"
        }
        $self Write "<success xmlns='urn:xmpp:sasl:2'>$body</success>"
        if {$resumed || $bound} {
            set Phase active
            $self Record [list ready $resumed]
            if {$options(-features-after-bound)} {
                $self Write "<stream:features><ver xmlns='urn:xmpp:features:rosterver'/>$options(-post-features)</stream:features>"
            }
            if {$resumed && $options(-replay)} { $self Replay [dict get $Req resume_h] }
        } else {
            # Authenticated, not bound: the features follow, no restart.
            $self Write [$self PostAuthFeatures]
            set Phase postauth
        }
    }
}

namespace eval fpeer {
    variable OAUTH_DISCOVERY_URL https://example.test/.well-known/oauth-authorization-server
    # tackycrypto where it loads (the backend suites), tcllib's otherwise (the
    # contract suite under test-core, which loads neither backend nor it).
    variable Crypto [expr {![catch {package require tacky::crypto}]}]
    if {!$Crypto} { package require sha1 }
}

proc fpeer::Digest {hash data} {
    variable Crypto
    if {$Crypto} { return [tacky::crypto::digest $hash $data] }
    if {$hash eq "sha-1"} { return [::sha1::sha1 -bin $data] }
    return [::sha2::sha256 -bin $data]
}

proc fpeer::Hmac {hash key data} {
    variable Crypto
    if {$Crypto} { return [tacky::crypto::hmac $hash $key $data] }
    if {$hash eq "sha-1"} { return [::sha1::hmac -bin -key $key $data] }
    return [::sha2::hmac -bin -key $key $data]
}

proc fpeer::Pbkdf2 {hash password salt iterations len} {
    variable Crypto
    if {$Crypto} { return [tacky::crypto::pbkdf2 $hash $password $salt $iterations $len] }
    # RFC 8018 with one block, which both hashes' key lengths fit in.
    set u [Hmac $hash $password "$salt\x00\x00\x00\x01"]
    set t $u
    for {set i 1} {$i < $iterations} {incr i} {
        set u [Hmac $hash $password $u]
        binary scan $t cu* a
        binary scan $u cu* b
        set t [binary format cu* [lmap x $a y $b {expr {$x ^ $y}}]]
    }
    return [string range $t 0 [expr {$len - 1}]]
}

# XEP-0474: the offer sorted and joined by U+001E, then U+001F and the
# channel-binding types the same way when named, under the mechanism's hash.
proc fpeer::SsdpHash {mech offered cbtypes} {
    set s [join [lsort $offered] \x1e]
    if {$cbtypes ne "absent"} { append s \x1f [join [lsort $cbtypes] \x1e] }
    return [Digest [expr {[string match SCRAM-SHA-1* $mech] ? "sha-1" : "sha-256"}] \
        [encoding convertto utf-8 $s]]
}

proc fpeer::Child {node tag {ns ""}} {
    if {$node eq ""} { return "" }
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq $tag && ($ns eq "" || [dict get $c ns] eq $ns)} { return $c }
    }
    return ""
}

proc fpeer::Attr {node name} {
    if {$node eq "" || ![dict exists $node attrs $name]} { return "" }
    return [dict get $node attrs $name]
}

proc fpeer::Body {node} {
    if {$node eq ""} { return "" }
    return [string trim [dict get $node body]]
}

# -- the mock stream, linked to the peer -----------------------------------------
#
# tests/client/mock_stream.tcl plays the stream core with scripted events; this
# puts the peer behind it instead, over a loopback socket, so a session test
# runs a whole negotiation against the peer with no TLS and no Rust: what the
# session writes (the mock's wire text) goes to the peer, what the peer
# writes is parsed and delivered as the core's header, element and footer
# events. The channel-binding bytes the peer holds (-bindings) are the ones
# the test gives the mock (mockstream::binding), standing in for the relay's.

namespace eval fpeer::link {
    variable Links
    array set Links {}
    variable Headers
    array set Headers {}
}

proc fakepeer_link {h peer {link {}}} {
    variable ::fpeer::link::Links
    set chan [socket 127.0.0.1 [$peer port]]
    fconfigure $chan -blocking 0 -buffering none -encoding utf-8 -translation lf
    set Links($h) $chan
    set ::fpeer::link::Headers($h) 0
    fpeer::link::Read $h
    fpeer::link::Pump $h
    mockstream::opened $h $link
}

proc fakepeer_unlink {h} {
    variable ::fpeer::link::Links
    if {![info exists Links($h)]} return
    ::jab::cancelRead $Links($h)
    catch {close $Links($h)}
    unset Links($h)
}

# A fresh reader for the peer's side: at the start, and at every restart,
# where the peer opens a new document.
proc fpeer::link::Read {h} {
    variable Links
    set chan $Links($h)
    ::jab::cancelRead $chan
    ::jab::readChannel $chan \
        -command [list fpeer::link::Element $h] \
        -header-command [list fpeer::link::Header $h] \
        -footer-command [list fpeer::link::Footer $h] \
        -error-command [list fpeer::link::Gone $h]
}

# What the session wrote since the last look, to the peer; every few
# milliseconds while linked (a restart header has no element after it to
# carry it).
proc fpeer::link::Pump {h} {
    variable Links
    if {![info exists Links($h)]} return
    if {![mockstream::exists $h]} {
        fakepeer_unlink $h
        return
    }
    set text [mockstream::wire $h]
    if {[string first <stream:stream $text] >= 0} {
        # Our header: after the first, a restart, and the peer's answer is
        # a new document.
        variable Headers
        if {[incr Headers($h)] > 1} { Read $h }
    }
    if {$text ne ""} {
        if {[catch {puts -nonewline $Links($h) $text}]} {
            fakepeer_unlink $h
            return
        }
        if {[string match *</stream:stream>* $text]} {
            fakepeer_unlink $h
            return
        }
    }
    after 2 [list fpeer::link::Pump $h]
}

proc fpeer::link::Header {h node} {
    if {[mockstream::exists $h]} { mockstream::header $h [dict get $node attrs] }
}

proc fpeer::link::Element {h node} {
    if {![mockstream::exists $h]} return
    # The reader names the stream's own namespace in full and leaves
    # jabber:client stanzas without one; the core gives both.
    if {[dict get $node ns] eq ""} { dict set node ns jabber:client }
    mockstream::element $h [fpeer::link::Ns $node]
}

# Children the reader left without a namespace inherit their parent's.
proc fpeer::link::Ns {node {parent jabber:client}} {
    if {[dict get $node ns] eq ""} { dict set node ns $parent }
    set kids {}
    foreach c [dict get $node children] { lappend kids [Ns $c [dict get $node ns]] }
    dict set node children $kids
    return $node
}

proc fpeer::link::Footer {h args} {
    if {[mockstream::exists $h]} { mockstream::footer $h }
}

proc fpeer::link::Gone {h args} {
    variable Links
    fakepeer_unlink $h
    if {[mockstream::exists $h]} { mockstream::closed $h eof "the peer closed the connection" }
}
