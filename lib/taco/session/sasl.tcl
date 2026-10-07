# Authentication: RFC 6120 SASL and XEP-0388 SASL2, and the policy that picks
# a mechanism (R1-R4, R8 and R9 of the stream-core design; native/tacky-xmpp's
# auth.rs and stream.rs were the specification, and their tests are ported to
# tests/taco/test_session_sasl.tcl).
#
# The policy, in order, and not negotiable:
#
#   1. a FAST token (XEP-0484), SASL2 only, under the HT-* mechanism it was
#      issued for (fast.tcl decides whether this stream can present it);
#   2. an OAuth token (XEP-0493): OAUTHBEARER, else ejabberd's X-OAUTH2, only
#      under TLS, since both put the token on the wire as it is;
#   3. SCRAM-SHA-256-PLUS, then SCRAM-SHA-1-PLUS: bound to this TLS channel,
#      so a proxy holding a valid certificate still cannot relay the login;
#   4. SCRAM-SHA-256, then SCRAM-SHA-1, with gs2 `y` when this stream could
#      bind but was not offered -PLUS (RFC 5802 §6), `n` otherwise;
#   5. PLAIN, only under TLS.
#
# Channel binding (XEP-0440). A server naming its types gets -PLUS bound to
# one of them this stream can compute: the exporter when named, else
# tls-server-end-point when that is -- ejabberd names the end point alone,
# and a wrong gs2 header there fails every login. A stream that can bind,
# offered -PLUS under a list naming no type it has, is refused rather than
# answered with `n`: the list is whoever terminates TLS's to write. A server
# naming no types is taken at its mechanism list, the exporter being RFC
# 5802's meaning there; the end point alone (TLS 1.2) is not guessed at.
#
# The exception rule (R3). A certificate accepted only by the user's
# time-limited exception (`exception` in the link, a pin not counting) may be
# anyone's on the path: such a stream gets SCRAM-*-PLUS or a bound HT token
# and nothing else -- no PLAIN, no unbound SCRAM proof over a salt the peer
# chose, no bearer token, no HT-SHA-256-NONE, no OAuth discovery.
#
# XEP-0474: the first SCRAM challenge's h= must be the hash of what this
# client saw offered (the mechanisms sorted and joined by U+001E, then U+001F
# and the XEP-0440 types the same way when named), under the mechanism's own
# hash; a server sending none has nothing to check. The iteration count is
# checked there too, before PBKDF2 runs on the event loop's thread.
#
# SASL2 is one round trip after TLS: the <authenticate/> carries the first
# message, the <user-agent/>, Bind 2 with its inline requests (bind.tcl), the
# XEP-0198 <resume/> when one is held and the offer has room for it, and the
# FAST token or token request; the <success/> binds or resumes and nothing
# restarts. A token refused as dead, or an OAuth token refused, is followed
# on the same stream by the next credential, the server still holding its
# offer. XEP-0480 upgrade tasks are asked for on a password login and
# answered with the salted password, at most 1,000,000 iterations.
#
# A discovery dial (-oauth-discover 1) presents OAUTHBEARER with an empty
# token, reports the RFC 7628 error's openid-configuration (https, or http
# to this machine) as oauth_discovery, and ends with an auth error saying
# "OAuth discovery complete"; it never signs in and never sends a credential.
#
# No credential reaches a log line or an error text: not the password, not a
# token, not a SCRAM message.
#
# The `sasl` key holds this file's state for the dial: mech kind sasl2 offer
# offered cbtypes ssdp scram (hash clientfirst serversig verified) bearer
# (errored status discovered) upgrades task done, and oauth_dead -- the OAuth
# token refused, kept across dials so that none presents it again.

namespace eval ::tacky::session::sasl {
    namespace path ::tacky::session
    variable NS_SASL urn:ietf:params:xml:ns:xmpp-sasl
    variable NS_SASL2 urn:xmpp:sasl:2
    variable NS_SASL_CB urn:xmpp:sasl-cb:0
    variable NS_FAST urn:xmpp:fast:0
    variable NS_SM urn:xmpp:sm:3
    variable NS_BIND urn:ietf:params:xml:ns:xmpp-bind
    variable NS_UPGRADE urn:xmpp:sasl:upgrade:0
    variable NS_SCRAM_UPGRADE urn:xmpp:scram-upgrade:0
    variable NS_STREAM http://etherx.jabber.org/streams
    variable UPGRADES {UPGR-SCRAM-SHA-256 UPGR-SCRAM-SHA-1}
    variable MAX_UPGRADE_ITERATIONS 1000000
    variable EXCEPTION_ONLY "the server's certificate is accepted only by an exception; only a channel-bound mechanism is used on it"
}

# -- small things ------------------------------------------------------------

proc ::tacky::session::sasl::E {tag ns {attrs {}} {children {}} {body ""}} {
    return [dict create tag $tag ns $ns attrs $attrs children $children body $body tail ""]
}

proc ::tacky::session::sasl::Child {node tag {ns ""}} {
    if {$node eq ""} { return "" }
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq $tag && ($ns eq "" || [dict get $c ns] eq $ns)} { return $c }
    }
    return ""
}

proc ::tacky::session::sasl::Children {node tag {ns ""}} {
    set out {}
    if {$node eq ""} { return $out }
    foreach c [dict get $node children] {
        if {[dict get $c tag] eq $tag && ($ns eq "" || [dict get $c ns] eq $ns)} { lappend out $c }
    }
    return $out
}

proc ::tacky::session::sasl::Cfg {S key} { return [dict get [Get $S config] $key] }

proc ::tacky::session::sasl::Put {S key value} { Dset $S sasl $key $value }
proc ::tacky::session::sasl::Take {S key {default ""}} { return [Dget $S sasl $key $default] }

# Raise a refusal: the reason the auth error carries.
proc ::tacky::session::sasl::Refuse {reason} {
    return -code error -level 2 -errorcode {TACKY SASL REFUSED} $reason
}

proc ::tacky::session::sasl::Encrypted {S} { return [expr {[Get $S encrypted] eq "1"}] }

# A certificate accepted only by an exception; a pin is not one.
proc ::tacky::session::sasl::Exception {S} {
    set link [Get $S link]
    return [expr {[dict exists $link exception] && [dict get $link exception] eq "1"
                  && !([dict exists $link pinned] && [dict get $link pinned] eq "1")}]
}

# The bytes of a channel binding this stream has, or "" (tacky::stream says
# UNAVAILABLE for one it has not).
proc ::tacky::session::sasl::Binding {S type} {
    set h [Get $S stream]
    if {$h eq "" || [catch {tacky::stream binding $h $type} bytes]} { return "" }
    return $bytes
}

# The OAuth token to present: the configured one, unless it is the one a
# server refused.
proc ::tacky::session::sasl::OAuth {S} {
    set t [Cfg $S -oauth-token]
    if {$t eq "" || $t eq [Take $S oauth_dead]} { return "" }
    return $t
}

proc ::tacky::session::sasl::B64 {bytes} { return [binary encode base64 $bytes] }

proc ::tacky::session::sasl::Unb64 {text} {
    set text [string map {" " "" "\n" "" "\r" "" "\t" ""} $text]
    if {$text eq "" || $text eq "="} { return "" }
    return [binary decode base64 -strict $text]
}

proc ::tacky::session::sasl::Log {S text} { session::Log $S debug $text }

# Fail the authentication: an auth error, the connection over.
proc ::tacky::session::sasl::Fail {S reason {condition ""} {relink ""}} {
    Put $S mech ""
    session::End $S auth $reason $condition $relink
}

# The condition a <failure/> names: its first child that is not <text/>.
proc ::tacky::session::sasl::Condition {node} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "text"} { return [dict get $c tag] }
    }
    return undefined-condition
}

# -- the policy ----------------------------------------------------------------

# What this stream can bind: {exporter BYTES end-point BYTES}, either "".
# The TLS 1.2 exporter is not among them: SCRAM never binds to it.
proc ::tacky::session::sasl::Bindable {S} {
    return [dict create exporter [Binding $S exporter] end-point [Binding $S end-point]]
}

# Whether a token or username would move a SASL message's field boundaries
# (RFC 7628 §3.1: ^A ends an OAUTHBEARER field, NUL an X-OAUTH2 one).
proc ::tacky::session::sasl::Controlled {s} {
    return [regexp {[\x00-\x1f\x7f]} $s]
}

# The bare JID OAUTHBEARER names as the authorization identity, "" without a
# username or a domain, escaped as RFC 5801 §4 escapes it.
proc ::tacky::session::sasl::Authzid {user domain} {
    if {$user eq "" || $domain eq ""} { return "" }
    return [string map {= =3D , =2C} $user@$domain]
}

proc ::tacky::session::sasl::BearerInitial {authzid token} {
    set a [expr {$authzid eq "" ? "" : "a=$authzid"}]
    return [encoding convertto utf-8 "n,$a,\x01auth=Bearer $token\x01\x01"]
}

# The mechanism the policy picks out of OFFERED for credentials CREDS (a dict
# username password oauth domain) on a stream that is ENCRYPTED, can bind
# BINDABLE (Bindable's dict) and was told CBTYPES (the XEP-0440 list, or
# "absent" when the features named none): a dict {mech kind gs2 cbtype cb},
# or a Refuse with the reason. auth.rs's select_with, rule for rule.
proc ::tacky::session::sasl::SelectWith {offered creds encrypted bindable cbtypes} {
    set user [dict get $creds username]
    set password [dict get $creds password]
    set oauth [dict get $creds oauth]
    if {$oauth ne ""} {
        if {[Controlled $oauth] || [Controlled $user]} {
            Refuse "authentication failed: the OAuth token or username holds a control character, which RFC 7628 does not allow"
        }
        set bearer [expr {"OAUTHBEARER" in $offered}]
        set x [expr {"X-OAUTH2" in $offered}]
        if {$encrypted && $bearer} { return [dict create mech OAUTHBEARER kind bearer gs2 "" cbtype "" cb ""] }
        if {$encrypted && $x} { return [dict create mech X-OAUTH2 kind xoauth2 gs2 "" cbtype "" cb ""] }
        if {$password eq ""} {
            if {$bearer || $x} {
                Refuse "authentication failed: the OAuth token is not sent on an unencrypted stream, and no password is held"
            }
            Refuse "authentication failed: an OAuth token is held, the server offers neither OAUTHBEARER nor X-OAUTH2, and no password is held"
        }
    }
    set exporter [dict get $bindable exporter]
    set endPoint [dict get $bindable end-point]
    set ours [expr {$exporter ne "" ? "tls-exporter" : ""}]
    set bindable [expr {$ours ne "" || $endPoint ne ""}]
    set plusOffered [expr {"SCRAM-SHA-256-PLUS" in $offered || "SCRAM-SHA-1-PLUS" in $offered}]
    set named [expr {$cbtypes ne "absent"}]

    # What -PLUS binds to on this stream, if anything.
    set cbtype ""
    set cb ""
    if {$named} {
        if {$ours ne "" && $ours in $cbtypes} {
            lassign [list tls-exporter $exporter] cbtype cb
        } elseif {$endPoint ne "" && "tls-server-end-point" in $cbtypes} {
            lassign [list tls-server-end-point $endPoint] cbtype cb
        }
    } elseif {$ours ne ""} {
        lassign [list tls-exporter $exporter] cbtype cb
    }

    if {$plusOffered && $bindable && $cbtype eq "" && $named} {
        # The server binds -PLUS to types of which this stream has none: an
        # edited list, or a server this client cannot bind to. `n` here is
        # what the edit would be for.
        set have {}
        if {$ours ne ""} { lappend have $ours }
        if {$endPoint ne ""} { lappend have tls-server-end-point }
        set list [expr {[llength $cbtypes] ? [join $cbtypes ", "] : "no type"}]
        Refuse "authentication failed: the server binds SCRAM only to $list, and this stream can offer [join $have { and }] alone"
    }
    if {$cbtype ne ""} {
        foreach m {SCRAM-SHA-256-PLUS SCRAM-SHA-1-PLUS} {
            if {$m in $offered} {
                return [dict create mech $m kind scram gs2 p=$cbtype cbtype $cbtype cb $cb]
            }
        }
    }
    set gs2 [expr {$bindable && !$plusOffered ? "y" : "n"}]
    foreach m {SCRAM-SHA-256 SCRAM-SHA-1} {
        if {$m in $offered} {
            return [dict create mech $m kind scram gs2 $gs2 cbtype "" cb ""]
        }
    }
    if {"PLAIN" in $offered} {
        if {!$encrypted} {
            # PLAIN in the clear puts the password on the wire; a server
            # offering it there is misconfigured or not the server you think.
            Refuse "authentication failed: server offered only PLAIN on an unencrypted stream"
        }
        return [dict create mech PLAIN kind plain gs2 "" cbtype "" cb ""]
    }
    Refuse "no supported SASL mechanism offered"
}

# SelectWith on a stream an exception let through: SCRAM-*-PLUS or nothing,
# the OAuth token left unsent whatever is held (auth.rs's select_bound).
proc ::tacky::session::sasl::SelectBound {offered creds bindable cbtypes} {
    variable EXCEPTION_ONLY
    set plus [lsearch -all -inline -glob $offered SCRAM-*-PLUS]
    if {![llength $plus]} {
        set listed [expr {[llength $offered] ? [join $offered ", "] : "nothing"}]
        Refuse "authentication failed: $EXCEPTION_ONLY, and the server offers $listed"
    }
    if {[dict get $creds password] eq ""} {
        Refuse "authentication failed: $EXCEPTION_ONLY, and no password is held to prove with SCRAM-PLUS"
    }
    dict set creds oauth ""
    if {[catch {SelectWith $plus $creds 1 $bindable $cbtypes} pick opts]} {
        if {$pick ne "no supported SASL mechanism offered"} {
            return -options $opts $pick
        }
        set pick ""
    }
    if {$pick eq "" || ![string match *-PLUS [dict get $pick mech]]} {
        Refuse "authentication failed: $EXCEPTION_ONLY, and this stream has nothing to bind [join $plus {, }] to"
    }
    return $pick
}

# The credentials the policy reads.
proc ::tacky::session::sasl::Creds {S} {
    return [dict create username [Cfg $S -username] password [Cfg $S -password] \
        oauth [OAuth $S] domain [Cfg $S -domain]]
}

# The XEP-0440 types the features carrying the mechanisms name, "absent"
# when they have no <sasl-channel-binding/>.
proc ::tacky::session::sasl::CbTypes {features} {
    variable NS_SASL_CB
    set cb [Child $features sasl-channel-binding $NS_SASL_CB]
    if {$cb eq ""} { return absent }
    set out {}
    foreach c [Children $cb channel-binding $NS_SASL_CB] {
        if {[dict exists $c attrs type]} { lappend out [dict get $c attrs type] }
    }
    return $out
}

# The policy's pick for OFFERED on this stream, OAuth discovery and the
# exception rule included.
proc ::tacky::session::sasl::Pick {S offered cbtypes} {
    variable EXCEPTION_ONLY
    set creds [Creds $S]
    if {[Cfg $S -oauth-discover]} {
        # The URL the challenge names is where the user signs in: on a
        # stream anyone on the path could rewrite, or under a certificate
        # anyone could have presented, it would be theirs to choose.
        if {![Encrypted $S]} {
            Refuse "authentication failed: OAuth discovery needs TLS, and this stream is not encrypted"
        }
        if {[Exception $S]} {
            Refuse "authentication failed: $EXCEPTION_ONLY, and OAuth discovery is not"
        }
        if {"OAUTHBEARER" ni $offered} {
            Refuse "authentication failed: the server offers no OAUTHBEARER (XEP-0493)"
        }
        return [dict create mech OAUTHBEARER kind bearer gs2 "" cbtype "" cb "" discover 1]
    }
    if {[Exception $S]} {
        return [SelectBound $offered $creds [Bindable $S] $cbtypes]
    }
    return [SelectWith $offered $creds [Encrypted $S] [Bindable $S] $cbtypes]
}

# What the policy would choose for FEATURES (a <stream:features/> node), for
# the suites: the mechanism's name, or "error: REASON".
proc ::tacky::session::sasl::Mechanisms {S features} {
    variable NS_SASL
    variable NS_SASL2
    set offer [Child $features authentication $NS_SASL2]
    if {$offer ne ""} {
        set offered [Offered $offer mechanism $NS_SASL2]
    } else {
        set offered [Offered [Child $features mechanisms $NS_SASL] mechanism $NS_SASL]
    }
    if {[catch {Pick $S $offered [CbTypes $features]} pick]} { return [list error $pick] }
    return [dict get $pick mech]
}

proc ::tacky::session::sasl::Offered {node tag ns} {
    set out {}
    foreach m [Children $node $tag $ns] { lappend out [string trim [dict get $m body]] }
    return $out
}

# The first message of the mechanism PICK: the bytes, with the SCRAM state
# kept for the challenge.
proc ::tacky::session::sasl::Initial {S pick} {
    set user [Cfg $S -username]
    switch -- [dict get $pick kind] {
        plain {
            return [encoding convertto utf-8 "\x00$user\x00[Cfg $S -password]"]
        }
        bearer {
            set token [expr {[dict exists $pick discover] ? "" : [OAuth $S]}]
            return [BearerInitial [Authzid $user [Cfg $S -domain]] $token]
        }
        xoauth2 {
            return [encoding convertto utf-8 "\x00$user\x00[OAuth $S]"]
        }
        scram {
            set hash [scram::Hash [dict get $pick mech]]
            set first [scram::ClientFirst $hash $user [scram::Nonce] [dict get $pick gs2]]
            Put $S scram [dict create hash $hash clientfirst $first cb [dict get $pick cb] \
                serversig "" verified 0]
            Put $S ssdp 1
            return [encoding convertto utf-8 $first]
        }
    }
}

# Record what was chosen, for `status`'s link.
proc ::tacky::session::sasl::Note {S mech cbtype sasl2} {
    set auth [Get $S auth]
    dict set auth sasl_mechanism $mech
    set ht {HT-SHA-256-EXPR tls-exporter HT-SHA-256-ENDP tls-server-end-point}
    if {$cbtype eq "" && [dict exists $ht $mech]} { set cbtype [dict get $ht $mech] }
    dict set auth channel_binding $cbtype
    dict set auth sasl2 $sasl2
    Set $S auth $auth
}

# -- the start ---------------------------------------------------------------

# The pre-authentication FEATURES: SASL2 when offered, else RFC 6120 SASL. 0
# when they offer neither, for the caller to hand them over (bare mode) or
# end the stream (a client that cannot authenticate is not given a session).
proc ::tacky::session::sasl::Begin {S features} {
    variable NS_SASL
    variable NS_SASL2
    set dead [Take $S oauth_dead]
    Set $S sasl [dict create mech "" kind "" sasl2 0 offer "" offered {} cbtypes absent \
        ssdp 0 scram "" bearer "" upgrades {} task "" verified 0 done 0 retry_offered {} \
        oauth_dead $dead]
    set offer [Child $features authentication $NS_SASL2]
    set cbtypes [CbTypes $features]
    Put $S cbtypes $cbtypes
    if {$offer ne ""} {
        stream::Phase $S sasl
        Start2 $S $offer 1
        return 1
    }
    set mechs [Child $features mechanisms $NS_SASL]
    if {$mechs eq ""} { return 0 }
    stream::Phase $S sasl
    Start $S [Offered $mechs mechanism $NS_SASL]
    return 1
}

# Answer an RFC 6120 <mechanisms/> offer with one <auth/>.
proc ::tacky::session::sasl::Start {S offered} {
    variable NS_SASL
    Put $S sasl2 0
    Put $S offered $offered
    if {[catch {Pick $S $offered [Take $S cbtypes absent]} pick]} {
        Fail $S $pick
        return
    }
    set initial [Initial $S $pick]
    Begun $S $pick
    Note $S [dict get $pick mech] [dict get $pick cbtype] 0
    session::Send $S [E auth $NS_SASL [dict create mechanism [dict get $pick mech]] {} [B64 $initial]]
}

proc ::tacky::session::sasl::Begun {S pick} {
    Put $S mech [dict get $pick mech]
    Put $S kind [dict get $pick kind]
    Put $S discover [dict exists $pick discover]
    Put $S bearer [dict create errored 0 status "" discovered 0]
    Put $S verified 0
    if {[dict get $pick kind] ne "scram"} { Put $S ssdp 0 }
}

# Answer a SASL2 <authentication/> OFFER with one <authenticate/>.
# ALLOWTOKEN is 0 on the retry after a refused FAST token, so the same token
# is not presented twice.
proc ::tacky::session::sasl::Start2 {S offer allowToken} {
    variable NS_SASL2
    variable NS_FAST
    variable NS_SM
    variable NS_UPGRADE
    variable UPGRADES
    Put $S sasl2 1
    Put $S offer $offer
    Put $S upgrades {}
    Put $S task ""
    set offered [Offered $offer mechanism $NS_SASL2]
    Put $S offered $offered

    if {[Cfg $S -oauth-discover]} {
        # Nothing but the empty token: no user agent to key a FAST token on,
        # no bind and no resume id, since this stream never signs in.
        if {[catch {Pick $S $offered [Take $S cbtypes absent]} pick]} {
            Fail $S $pick
            return
        }
        set initial [Initial $S $pick]
        Begun $S $pick
        Note $S OAUTHBEARER "" 1
        session::Send $S [E authenticate $NS_SASL2 {mechanism OAUTHBEARER} \
            [list [E initial-response $NS_SASL2 {} {} [B64 $initial]]]]
        return
    }

    set inline [Child $offer inline $NS_SASL2]
    set fastMechs [fast::Mechanisms $offer]
    # The token first: that is what it is for.
    set token ""
    if {$allowToken} { set token [fast::Present $S $fastMechs] }
    set pick ""
    if {$token ne ""} {
        set m [dict get $token mechanism]
        set pick [dict create mech $m kind ht gs2 "" cbtype "" cb [dict get $token cb]]
        set initial [fast::Proof $S $token]
    } else {
        Dset $S fast presented ""
        set password [Cfg $S -password]
        if {$password eq "" && [OAuth $S] eq ""} {
            # A device signed in from a QR code has a token and nothing else:
            # say why it cannot be used rather than run SCRAM with an empty
            # password to a not-authorized.
            set held [fast::Held $S]
            if {$held ne "" && !$allowToken} {
                Fail $S "authentication failed: the FAST token for $held was refused and no password is held"
            } elseif {$held ne ""} {
                Fail $S "authentication failed: the FAST token needs $held, which this stream cannot offer, and no password is held"
            } else {
                Fail $S "authentication failed: no password and no FAST token"
            }
            return
        }
        if {[catch {Pick $S $offered [Take $S cbtypes absent]} pick]} {
            Fail $S $pick
            return
        }
        set initial [Initial $S $pick]
    }
    Begun $S $pick
    set name [dict get $pick mech]

    # Ask for a token on every password or OAuth login the server can issue
    # one for, and on a token login only when the host wants this one
    # invalidated: rotation is otherwise the server's call (XEP-0484 §3.3).
    set requested ""
    Dset $S fast requested ""
    if {[llength $fastMechs] && ($token eq "" || [dict get $token invalidate])} {
        set requested [fast::Request $S $fastMechs]
    }

    set kids {}
    if {$initial ne ""} { lappend kids [E initial-response $NS_SASL2 {} {} [B64 $initial]] }
    set ua [list [E software $NS_SASL2 {} {} [bind::Software $S]]]
    if {[Cfg $S -device-name] ne ""} {
        lappend ua [E device $NS_SASL2 {} {} [Cfg $S -device-name]]
    }
    lappend kids [E user-agent $NS_SASL2 [dict create id [UserAgent $S]] $ua]
    # Resume and bind together: the server resumes if it can and binds
    # afresh if it cannot (XEP-0386 §3.3). A resume the offer has no room
    # for (no inline <sm/>) waits for the post-authentication features.
    if {[Child $inline sm $NS_SM] ne "" && [sm::Resumable $S]} {
        set resume [sm::Request $S]
        if {$resume ne ""} { lappend kids $resume }
    }
    set bind [bind::Request $S $offer]
    if {$bind ne ""} { lappend kids $bind }
    if {$token ne ""} {
        set a [dict create count [dict get $token count]]
        if {[dict get $token invalidate]} { dict set a invalidate true }
        lappend kids [E fast $NS_FAST $a]
    }
    if {$requested ne ""} {
        lappend kids [E request-token $NS_FAST [dict create mechanism $requested]]
    }
    # XEP-0480: with the password in hand, let the server keep the hashes it
    # offers to upgrade to. Never on a token login (no password to derive
    # from) or an OAuth one (which does not prove the password).
    if {$token eq "" && [Cfg $S -password] ne "" && $name ni {OAUTHBEARER X-OAUTH2}} {
        set asked {}
        foreach u [Children $offer upgrade $NS_UPGRADE] {
            set u [string trim [dict get $u body]]
            if {$u in $UPGRADES && $u ni $asked} {
                lappend kids [E upgrade $NS_UPGRADE {} {} $u]
                lappend asked $u
            }
        }
        Put $S upgrades $asked
    }

    Note $S $name [dict get $pick cbtype] 1
    Dset $S auth fast [expr {[llength $fastMechs] || $token ne ""}]
    session::Send $S [E authenticate $NS_SASL2 [dict create mechanism $name] $kids]
    if {$token ne ""} { fast::Used $S }
}

# The XEP-0388 <user-agent id/>: the host's UUID, or one derived from the
# account and resource exactly as the Rust session derived it (a version 8
# UUID over SHA-256), so that the FAST tokens a server keyed on it keep
# working across the change.
proc ::tacky::session::sasl::UserAgent {S} {
    set id [Cfg $S -user-agent-id]
    if {$id ne ""} { return $id }
    set seed "tacky-xmpp user-agent\x00[Cfg $S -username]@[Cfg $S -domain]/[Cfg $S -resource]"
    binary scan [string range [tclcrypto::digest sha-256 [encoding convertto utf-8 $seed]] 0 15] cu* b
    lset b 6 [expr {([lindex $b 6] & 0x0f) | 0x80}]
    lset b 8 [expr {([lindex $b 8] & 0x3f) | 0x80}]
    set hex [binary encode hex [binary format cu* $b]]
    return [join [list [string range $hex 0 7] [string range $hex 8 11] [string range $hex 12 15] \
        [string range $hex 16 19] [string range $hex 20 31]] -]
}

# -- what the server says -----------------------------------------------------

# An element during `phase sasl`: 1 when it was this file's.
proc ::tacky::session::sasl::Handle {S node} {
    variable NS_SASL
    variable NS_SASL2
    variable NS_STREAM
    set tag [dict get $node tag]
    set ns [dict get $node ns]
    if {$tag eq "features" && $ns eq $NS_STREAM} {
        if {![Take $S done 0]} { return 0 }
        PostAuth $S $node
        return 1
    }
    if {$ns eq $NS_SASL2 && [Take $S sasl2 0]} {
        switch -- $tag {
            challenge    { Challenge $S $node $NS_SASL2 }
            success      { Success2 $S $node }
            failure      { Failure2 $S $node }
            continue     { Continue $S $node }
            task-data    { TaskData $S $node }
            default      { return 0 }
        }
        return 1
    }
    if {$ns eq $NS_SASL && ![Take $S sasl2 0]} {
        switch -- $tag {
            challenge { Challenge $S $node $NS_SASL }
            success   { Success $S $node }
            failure   { Failure $S $node }
            default   { return 0 }
        }
        return 1
    }
    return 0
}

# The post-authentication features, after an RFC 6120 restart or a SASL2
# <success/> that bound nothing: the resume the offer had no room for, else
# the bind.
proc ::tacky::session::sasl::PostAuth {S features} {
    variable NS_SM
    Set $S features $features
    Set $S provisional 0
    if {[sm::Resumable $S] && [Child $features sm $NS_SM] ne ""} {
        sm::Begin $S
        return
    }
    bind::Begin $S $features
}

# A challenge: SCRAM's server-first (checked first), RFC 7628's error report,
# or a SCRAM server-final some servers send as a challenge.
proc ::tacky::session::sasl::Challenge {S node ns} {
    if {[Take $S mech] eq ""} {
        Fail $S "authentication failed: no mechanism in progress"
        return
    }
    if {[catch {Unb64 [dict get $node body]} data]} {
        Fail $S "authentication failed: bad base64 challenge"
        return
    }
    switch -- [Take $S kind] {
        scram {
            set text [encoding convertfrom utf-8 $data]
            set sc [Take $S scram]
            if {[dict get $sc serversig] ne ""} {
                # The server-final as a challenge: proved here, answered empty.
                if {![scram::Verify $text [dict get $sc serversig]]} {
                    Fail $S "authentication failed: server signature rejected"
                    return
                }
                Dset $S sasl verified 1
                set response ""
            } else {
                if {![CheckServerFirst $S $text]} return
                if {[catch {scram::ClientFinal [dict get $sc hash] [Cfg $S -password] \
                        [dict get $sc clientfirst] $text [dict get $sc cb]} result]} {
                    Fail $S "authentication failed: $result"
                    return
                }
                lassign $result final sig
                dict set sc serversig $sig
                Put $S scram $sc
                set response [encoding convertto utf-8 $final]
            }
        }
        bearer {
            OAuthChallenge $S $data
            # RFC 7628 §3.2.3: a lone ^A ends the exchange, the failure follows.
            set response "\x01"
        }
        default {
            Fail $S "authentication failed: the server sent a challenge [Take $S mech] has no answer for"
            return
        }
    }
    session::Send $S [E response $ns {} {} [B64 $response]]
}

# The first SCRAM challenge: an iteration count this client will spend, and
# XEP-0474's hash of the offer, if the server sent one. 0 when it ended.
proc ::tacky::session::sasl::CheckServerFirst {S text} {
    if {![Take $S ssdp 0]} { return 1 }
    Put $S ssdp 0
    set i [scram::Iterations $text]
    if {$i ne "" && ![scram::IterationsOk $i]} {
        Fail $S "authentication failed: the server asks for $i SCRAM iterations; this client spends between 1 and $::tacky::session::scram::MAX_ITERATIONS"
        return 0
    }
    foreach part [split $text ,] {
        if {[string match h=* $part]} {
            set want [B64 [SsdpHash [Take $S mech] [Take $S offered] [Take $S cbtypes absent]]]
            if {[string range $part 2 end] ne $want} {
                Fail $S "authentication failed: SCRAM downgrade protection (XEP-0474): the server saw another mechanism list than this client did"
                return 0
            }
            break
        }
    }
    return 1
}

# XEP-0474's hash of an offer under MECHANISM's own hash function.
proc ::tacky::session::sasl::SsdpHash {mechanism offered cbtypes} {
    set s [join [lsort $offered] \x1e]
    if {$cbtypes ne "absent"} {
        append s \x1f [join [lsort $cbtypes] \x1e]
    }
    set hash [expr {[string match SCRAM-SHA-1* $mechanism] ? "sha-1" : "sha-256"}]
    return [tclcrypto::digest $hash [encoding convertto utf-8 $s]]
}

# RFC 7628 §3.2.2's error report: its status for the failure it announces,
# and on a discovery dial the provider's URL, which is what the dial is for.
proc ::tacky::session::sasl::OAuthChallenge {S data} {
    set c [JsonStrings [encoding convertfrom utf-8 $data]]
    set status [expr {[dict exists $c status] ? [dict get $c status] : ""}]
    Dset $S sasl bearer [dict create errored 1 status $status discovered [Dget $S sasl bearer discovered 0]]
    if {![Take $S discover 0]} return
    set url [expr {[dict exists $c openid-configuration] ? [dict get $c openid-configuration] : ""}]
    if {![DiscoveryUrlOk $url]} return
    set scope [expr {[dict exists $c scope] ? [dict get $c scope] : ""}]
    Dset $S sasl bearer discovered 1
    session::Emit $S [dict create type oauth_discovery url $url scope $scope]
}

# The string members of a flat JSON object, name -> value; members that are
# not strings are stepped over, and anything that is not an object gives an
# empty dict. Enough for RFC 7628's error object.
proc ::tacky::session::sasl::JsonStrings {text} {
    set out [dict create]
    set text [string trim $text]
    if {[string index $text 0] ne "\{"} { return $out }
    set i 1
    set n [string length $text]
    while {$i < $n} {
        regexp -start $i -indices {\A\s*} $text ws
        set i [expr {[lindex $ws 1] + 1}]
        set c [string index $text $i]
        if {$c eq "\}"} { return $out }
        if {$c eq ","} { incr i; continue }
        if {$c ne "\""} { return [dict create] }
        if {[catch {JsonString $text $i} r]} { return [dict create] }
        lassign $r key i
        if {![regexp -start $i -indices {\A\s*:\s*} $text sep]} { return [dict create] }
        set i [expr {[lindex $sep 1] + 1}]
        if {[string index $text $i] eq "\""} {
            if {[catch {JsonString $text $i} r]} { return [dict create] }
            lassign $r value i
            dict set out $key $value
            continue
        }
        # Not a string: step over it to the , or } that ends it.
        set depth 0
        while {$i < $n} {
            set c [string index $text $i]
            if {$c eq "\""} {
                if {[catch {JsonString $text $i} r]} { return [dict create] }
                set i [lindex $r 1]
                continue
            }
            if {$c in {\{ \[}} { incr depth }
            if {$c in {\} \]} && $depth > 0} { incr depth -1; incr i; continue }
            if {$c in {, \}} && $depth == 0} break
            incr i
        }
    }
    return [dict create]
}

# The JSON string starting at I (its opening quote): {value index-after}.
proc ::tacky::session::sasl::JsonString {text i} {
    set out ""
    incr i
    set n [string length $text]
    while {$i < $n} {
        set c [string index $text $i]
        incr i
        if {$c eq "\""} { return [list $out $i] }
        if {$c ne "\\"} { append out $c; continue }
        set e [string index $text $i]
        incr i
        switch -- $e {
            n { append out \n }
            t { append out \t }
            r { append out \r }
            b { append out \b }
            f { append out \f }
            u {
                set hex [string range $text $i [expr {$i + 3}]]
                if {![regexp {^[0-9A-Fa-f]{4}$} $hex]} { error "bad \\u escape" }
                scan $hex %x cp
                if {$cp >= 0xD800 && $cp <= 0xDFFF} { set cp 0xFFFD }
                append out [format %c $cp]
                incr i 4
            }
            "" { error "unterminated escape" }
            default { append out $e }
        }
    }
    error "unterminated string"
}

# What a discovery challenge may hand the host: https, or http to this
# machine (localhost, [::1], 127.0.0.0/8) -- the host's own rule for what
# it fetches -- and no control character.
proc ::tacky::session::sasl::DiscoveryUrlOk {url} {
    if {[regexp {[\x00-\x1f\x7f-\x9f]} $url]} { return 0 }
    set lower [string tolower $url]
    if {[string match https://* $lower]} { return [expr {[string length $lower] > 8}] }
    if {![string match http://* $lower]} { return 0 }
    set auth [lindex [split [string range $lower 7 end] "/?#"] 0]
    set host [lindex [split $auth @] end]
    if {[string index $host 0] eq "\["} {
        set host [string range $host 0 [string first "\]" $host]]
    } else {
        set host [lindex [split $host :] 0]
    }
    return [expr {$host in {localhost {[::1]}}
                  || [regexp {^127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$} $host]}]
}

# The proof a <success/> or <continue/> carries for the mechanism under way:
# SCRAM's server signature, HT's responder proof, nothing for PLAIN and the
# bearer mechanisms (TLS proved the server) -- but after RFC 7628's error
# challenge only a failure may follow. 1 when it holds.
proc ::tacky::session::sasl::Proved {S data} {
    switch -- [Take $S kind] {
        scram {
            if {[Take $S verified 0]} { return 1 }
            set sig [dict get [Take $S scram] serversig]
            return [expr {$sig ne "" && [scram::Verify [encoding convertfrom utf-8 $data] $sig]}]
        }
        ht { return [fast::Check $S $data] }
        bearer { return [expr {![Dget $S sasl bearer errored 0]}] }
        default { return 1 }
    }
}

# RFC 6120 <success/>: the server proved, the stream restarts.
proc ::tacky::session::sasl::Success {S node} {
    if {[Take $S mech] eq ""} {
        Fail $S "authentication failed: no mechanism in progress"
        return
    }
    if {[Take $S discover 0]} {
        Fail $S "authentication failed: OAuth discovery: the server accepted an empty token, and this dial does not sign in"
        return
    }
    if {[catch {Unb64 [dict get $node body]} data] || ![Proved $S $data]} {
        Fail $S "authentication failed: server signature rejected"
        return
    }
    Put $S mech ""
    Put $S done 1
    Log $S "authenticated with [Dget $S auth sasl_mechanism]; the stream restarts"
    stream::Restart $S
}

# RFC 6120 <failure/>. A refused OAuth token is followed by the password on
# the same stream (§6.4.5) when there is one.
proc ::tacky::session::sasl::Failure {S node} {
    set cond [Condition $node]
    set kind [Take $S kind]
    if {[Take $S mech] eq ""} {
        Fail $S "authentication failed: $cond" $cond
        return
    }
    Put $S mech ""
    if {$kind in {bearer xoauth2}} {
        if {[OAuthFailure $S $cond]} {
            Start $S [Take $S offered]
        }
        return
    }
    Fail $S "authentication failed: $cond" $cond
}

# The <failure/> that ends an OAuth mechanism. On a discovery dial it is the
# end, expected or not. A condition that says the token is bad
# (not-authorized, credentials-expired, or RFC 7628's invalid_token before
# it) makes it dead: reported, forgotten, and 1 when a password is held to
# try next. Any other condition says nothing against the token: kept, and
# the failure is the end. 0 when the attempt has ended.
proc ::tacky::session::sasl::OAuthFailure {S cond} {
    set status [Dget $S sasl bearer status]
    if {[Take $S discover 0]} {
        if {[Dget $S sasl bearer discovered 0]} {
            Fail $S "authentication failed: OAuth discovery complete: the server answered $cond" $cond
        } else {
            Fail $S "authentication failed: OAuth discovery failed: the server named no openid-configuration ($cond)" $cond
        }
        return 0
    }
    if {$cond ni {not-authorized credentials-expired} && $status ne "invalid_token"} {
        Fail $S "authentication failed: $cond" $cond
        return 0
    }
    set reported [expr {$cond eq "undefined-condition" && $status ne "" ? $status : $cond}]
    Put $S oauth_dead [Cfg $S -oauth-token]
    Log $S "OAuth token refused: $reported"
    session::Emit $S [dict create type oauth_token_rejected condition $reported]
    if {[Cfg $S -password] ne ""} { return 1 }
    Fail $S "authentication failed: $cond" $cond
    return 0
}

# A SASL2 <failure/>: a refused OAuth token or FAST token is followed by the
# next credential on the same stream, the server still holding its offer.
proc ::tacky::session::sasl::Failure2 {S node} {
    set cond [Condition $node]
    set kind [Take $S kind]
    if {[Take $S mech] eq ""} {
        Fail $S "authentication failed: $cond" $cond
        return
    }
    Put $S mech ""
    if {$kind in {bearer xoauth2}} {
        if {[OAuthFailure $S $cond]} {
            Start2 $S [Take $S offer] 0
        }
        return
    }
    if {$kind eq "ht"} {
        set sole [expr {[Cfg $S -password] eq "" && [OAuth $S] eq ""}]
        switch -- [fast::Rejected $S $cond $sole] {
            keep   { Fail $S "authentication failed: $cond" $cond 0 }
            relink { Fail $S "authentication failed: $cond" $cond 1 }
            end    { Fail $S "authentication failed: $cond" $cond 0 }
            retry  { Start2 $S [Take $S offer] 0 }
        }
        return
    }
    Fail $S "authentication failed: $cond" $cond
}

# XEP-0388 §2.6.3: the mechanism is done and the server wants a task before
# <success/>. The mechanism's final proof is here and is checked here. The
# one task this client performs is an XEP-0480 SCRAM upgrade it asked for;
# any other is a failed authentication.
proc ::tacky::session::sasl::Continue {S node} {
    variable NS_SASL2
    set tasks {}
    set list [Child $node tasks $NS_SASL2]
    foreach t [expr {$list eq "" ? {} : [dict get $list children]}] {
        lappend tasks [string trim [dict get $t body]]
    }
    set task ""
    foreach t $tasks {
        if {$t in [Take $S upgrades]} { set task $t; break }
    }
    if {$task eq ""} {
        set named [expr {[llength $tasks] ? [join $tasks ", "] : "(unnamed)"}]
        Fail $S "authentication failed: server requires a SASL2 task this client does not support: $named"
        return
    }
    if {![Take $S verified 0]} {
        set data ""
        set ad [Child $node additional-data $NS_SASL2]
        if {$ad ne "" && [catch {Unb64 [dict get $ad body]} data]} { set data "" }
        if {![Proved $S $data]} {
            Fail $S "authentication failed: server signature rejected"
            return
        }
        Put $S verified 1
    }
    Put $S task $task
    session::Send $S [E next $NS_SASL2 [dict create task $task]]
}

# XEP-0480 §3: the salt and count of the upgrade under way, answered with
# the salted password under them.
proc ::tacky::session::sasl::TaskData {S node} {
    variable NS_SASL2
    variable NS_SCRAM_UPGRADE
    variable MAX_UPGRADE_ITERATIONS
    set task [Take $S task]
    if {$task eq ""} {
        Fail $S "authentication failed: task data for no task under way"
        return
    }
    set salt [Child $node salt $NS_SCRAM_UPGRADE]
    if {$salt eq ""} {
        Fail $S "authentication failed: $task: task data without a salt"
        return
    }
    set i ""
    if {[dict exists $salt attrs iterations]} { set i [dict get $salt attrs iterations] }
    if {![regexp {^[0-9]+$} $i] || [scan $i %lld] < 1} {
        Fail $S "authentication failed: $task: no iteration count"
        return
    }
    set i [scan $i %lld]
    if {$i > $MAX_UPGRADE_ITERATIONS} {
        Fail $S "authentication failed: $task: $i iterations, more than the $MAX_UPGRADE_ITERATIONS this client spends"
        return
    }
    if {[catch {Unb64 [dict get $salt body]} bytes]} {
        Fail $S "authentication failed: $task: bad base64 salt"
        return
    }
    if {$bytes eq ""} {
        Fail $S "authentication failed: $task: an empty salt"
        return
    }
    set hash [expr {$task eq "UPGR-SCRAM-SHA-1" ? "sha-1" : "sha-256"}]
    set salted [scram::Salted $hash [Cfg $S -password] $bytes $i]
    session::Send $S [E task-data $NS_SASL2 {} [list [E hash $NS_SCRAM_UPGRADE {} {} [B64 $salted]]]]
}

# A SASL2 <success/>: the proof, then what came inline -- the resume or the
# bind (bind.tcl, which says Ready), the token -- and, when it bound
# nothing, the post-authentication features on the same stream.
proc ::tacky::session::sasl::Success2 {S node} {
    variable NS_SASL2
    variable NS_FAST
    variable NS_SM
    variable NS_BIND2
    if {[Take $S mech] eq ""} {
        Fail $S "authentication failed: no SASL2 exchange in progress"
        return
    }
    if {[Take $S discover 0]} {
        Fail $S "authentication failed: OAuth discovery: the server accepted an empty token, and this dial does not sign in"
        return
    }
    set data ""
    set ad [Child $node additional-data $NS_SASL2]
    if {$ad ne "" && [catch {Unb64 [dict get $ad body]} data]} { set data "" }
    if {![Take $S verified 0] && ![Proved $S $data]} {
        Fail $S "authentication failed: server signature rejected"
        return
    }
    Put $S mech ""
    Put $S done 1
    Set $S authenticated 1
    Log $S "authenticated with [Dget $S auth sasl_mechanism] (SASL2)"
    set token [Child $node token $NS_FAST]
    if {[Child $node resumed $NS_SM] ne "" || [Child $node bound urn:xmpp:bind:0] ne ""} {
        bind::Inline $S $node
    } else {
        # Authenticated, not bound: the post-authentication features follow
        # on the same stream (XEP-0388 §2.6.1), and the RFC 6120 bind (or
        # the resume the offer had no room for) takes it from there. A
        # refused inline resume is reported all the same.
        set failed [Child $node failed $NS_SM]
        if {$failed ne ""} { sm::Inline $S $failed }
    }
    if {$token ne ""} {
        fast::Issued $S $token
    } else {
        fast::Invalidated $S
    }
}
