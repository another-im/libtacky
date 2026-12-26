if 0 {
    XEP-0077 In-Band Registration — tacky module

    == Usage (via tacky API) ==

    tacky listen register <Form> $cmd
    tacky listen register <MediaReady> $cmd
    tacky listen register <Success> $cmd
    tacky listen register <Error> $cmd

    tacky register connect -domain example.com
    # → <Form> fires
    # → set data [tacky register form]
    # → user fills in fields
    # → tacky register submit -values {username alice password secret}
    # → <Success> or <Error> fires

    Multiple concurrent sessions are supported via -token.

    == Methods ==

    tacky register connect -domain $d ?-host $h? ?-port $p? ?-tls $t?
                           ?-url $wss? ?-token $tok? ?-preauth $invitation?
                           ?-challenge pow|captcha? ?-proxy $socks5?
                           ?-tor 0|1? ?-i2p 0|1?
        → Start registration handshake. Fires <Form> on success. Where it
          dials is an account's choice (account.tcl endpointOptions): -host
          and -port in place of $d and 5222, -tls starttls or direct, -url an
          RFC 7395 WebSocket endpoint (the browser client's only way in),
          the backend's -connect-host/-connect-port when none is named, and
          with nothing named the domain's SRV records. $d stays the domain
          the form is asked of. -host without -domain is the old spelling of
          the domain, kept for one release. -preauth is an XEP-0445
          invitation token (below); left out, the one `account add_from_uri`
          held for the domain, if any. -challenge is the XEP-0158
          challenge to answer when the server's form offers both (below):
          pow, the default, or captcha. -proxy, -tor and -i2p route the
          dial as an account's (proxy.tcl): through a SOCKS5 proxy, Tor or
          I2P, never Tor and I2P both.

    tacky register set_challenge ?-token $tok? -challenge pow|captcha
        → Answer the other challenge of a form that offers both: the form
          is rebuilt with that challenge's fields and fires <Form> again
          (and <MediaReady> for a captcha's image). Errors: no form, a
          challenge the form does not offer.

    tacky register form ?-token $tok?
        → Returns the form as a dict (see tacky/xmpp/base/forms.tcl).

    tacky register media ?-token $tok? -var $v
        → Returns raw media bytes for field $v, or "".

    tacky register submit ?-token $tok? -values {var val ...}
        → Submit filled form. Fires <Success> or <Error>. A stream the
          server closed while the form was open (its idle timeout) is
          dialled again first and the form asked for again; the answers go
          in the new one with no new <Form> unless it needs the user (see
          tacky_register_session's FormLive).

    tacky register cancel ?-token $tok?
        → Destroy session and clean up.

    == Events ==

    <Form>       -token $tok -challenges L -challenge C
                                            Form received, ready to query:
                                            L the XEP-0158 challenges the
                                            server offers (pow, captcha;
                                            {} for none), C the one the
                                            form now answers ("" for none)
    <MediaReady> -token $tok -var $v        Media data available for field
    <Success>    -token $tok                Registration succeeded
    <Error>      -token $tok -message $msg  Registration failed; when the
                 server refused, also -condition, -type and -text of its
                 stanza error (the text as it sent it, "" when none)

    == Proof of work or a CAPTCHA (XEP-0158) ==

    A server's form may carry a proof of work (the SHA-256 hashcash field,
    solved here on submit, never shown), a human challenge (ocr, qa and
    the other XEP-0158 answer fields, with their XEP-0231 images and the
    captcha-fallback-text/-url fields), or both: ejabberd 26.09 with
    captcha_pow and captcha_cmd marks both required and takes whichever is
    answered (the proof of work when its field has a value). The form the
    host sees answers one: the proof of work unless -challenge captcha
    (connect) or set_challenge chose the other; the other challenge's
    fields are left out of the form and so of the submit.

    == XEP-0445 Pre-Authenticated In-Band Registration ==

    An invitation link, xmpp:[user@]domain?register;preauth=TOKEN (made by
    the server's XEP-0401 command, or the ibr=y form of a XEP-0379 roster
    invitation), lets someone register at a server whose registration is
    otherwise closed. The token comes as -preauth, or from the link
    `account add_from_uri` was given (HoldPreauth: per domain, with the
    user name the link names, kept until a registration at the domain
    succeeds). A server that takes invitations says so with the stream
    feature <register xmlns='urn:xmpp:ibr-token:0'/>; there the session
    first sends

        <iq type='set' to='domain'><preauth xmlns='urn:xmpp:pars:0' token='TOKEN'/></iq>

    and asks for the form only once that is answered with a result; an
    error (an unknown or spent token) is the <Error>, with the server's
    text. A server without the feature is asked for the form as before,
    without the token (it would not know it), and whatever it refuses is
    its own error. A server that advertises only ibr-token and has no
    token presented is an <Error> saying registration needs an invitation.
    A user name the link names is filled into the form's empty username
    field (the server may insist on it: the invitation was for that one).

    == A certificate that does not verify (CERTPIN) ==

    The server's certificate refused on the way in is asked about as an
    account's is: `account <CertificateUntrusted>` with -acc the domain being
    registered at (the certificate comes before the form that names the
    user), -registration 1 and -token the session's, followed by the <Error>
    the failed dial causes. The answer is the account's methods with that
    domain as -acc (account trust_certificate, ignore_certificate_errors,
    untrust_certificate, certificates), which account.tcl hands here while
    no account has the JID: the answer is held for the domain (Held), every
    session dialling it dials again with it (a fresh <Form> follows), and
    the account `account add` makes on that domain starts with it in its
    store (TakeHeld, once). Nothing is written to any store before then; a
    backend that ends first forgets the answer.
}

# tacky_register — tacky-facing module
#
# Manages token → session map. Delegates to session objects.
# Emits events via $options(-owner) emit register ...

tacky::type tacky_register {
    option -owner -default ""

    variable Sessions -array {}
    # token -> the domain the session dials (lower case), for the
    # certificate answers held per domain (the header's CERTPIN).
    variable SessionHost -array {}
    # domain -> {host record ...}: the answers held (certificates.tcl records).
    variable Held -array {}
    # domain -> the report keys asked about, so a retry does not ask again.
    variable Asked -array {}
    # domain -> {host sha256 ...}: the certificate the last report per host
    # showed, what an ignore_certificate_errors there is bound to.
    variable Shown -array {}
    typevariable SHOWN_MAX 64
    # domain -> {token T username U}: the XEP-0445 invitation an
    # `account add_from_uri` link held for the next registration there.
    variable Preauth -array {}
    # session token -> the domain whose held invitation the session uses,
    # dropped when it registers.
    variable UsesHeld -array {}

    destructor {
        foreach {tok session} [array get Sessions] {
            catch {$session destroy}
        }
    }

    method connect {args} {
        array set opts {-domain "" -host "" -port "" -tls "" -url "" -proxy "" -tor "" -i2p ""
            -token "" -preauth "" -challenge pow}
        array set opts $args
        if {$opts(-challenge) ni {pow captcha}} {
            error "register connect: -challenge is pow or captcha, not \"$opts(-challenge)\""
        }
        # -host was the domain until -domain came (one release, gone after
        # it); beside -domain it is the host to dial, as an account's.
        if {$opts(-domain) eq ""} {
            set opts(-domain) $opts(-host)
            set opts(-host) ""
        }
        if {$opts(-domain) eq ""} { error "register connect: -domain is required" }
        set endpoint [$self Endpoint $opts(-domain) $opts(-host) $opts(-port) $opts(-tls) \
            $opts(-url) $opts(-proxy) $opts(-tor) $opts(-i2p)]

        if {[info exists Sessions($opts(-token))]} {
            catch {$Sessions($opts(-token)) destroy}
        }
        set domain [string tolower $opts(-domain)]
        set SessionHost($opts(-token)) $domain
        # A connect the user asked for asks again about a certificate.
        unset -nocomplain Asked($domain)
        unset -nocomplain UsesHeld($opts(-token))
        set username ""
        if {$opts(-preauth) eq "" && [info exists Preauth($domain)]} {
            set opts(-preauth) [dict get $Preauth($domain) token]
            set username [dict get $Preauth($domain) username]
            set UsesHeld($opts(-token)) $domain
        }
        set Sessions($opts(-token)) [tacky_register_session $self.session-[tacky::clock microseconds] \
            -host $opts(-domain) {*}$endpoint \
            -preauth $opts(-preauth) -username $username -challenge $opts(-challenge) \
            -conn-options [$self ConnOptions] \
            -tls-overrides [::tacky_cert::overrides [$self HeldFor $domain]] \
            -oncertificate [mymethod OnCertificate $opts(-token)] \
            -callback [mymethod OnSessionEvent $opts(-token)]]
        $Sessions($opts(-token)) connect
    }

    tackymethod form {args} {
        array set opts {-token ""}
        array set opts $args
        $self RequireSession $opts(-token)
        $Sessions($opts(-token)) form
    }

    method set_challenge {args} {
        array set opts {-token "" -challenge ""}
        array set opts $args
        $self RequireSession $opts(-token)
        $Sessions($opts(-token)) set_challenge $opts(-challenge)
    }

    tackymethod media {args} {
        array set opts {-token ""}
        array set opts $args
        $self RequireSession $opts(-token)
        $Sessions($opts(-token)) media -var $opts(-var)
    }

    method submit {args} {
        array set opts {-token ""}
        array set opts $args
        $self RequireSession $opts(-token)
        $Sessions($opts(-token)) submit -values $opts(-values)
    }

    method cancel {args} {
        array set opts {-token ""}
        array set opts $args
        if {[info exists Sessions($opts(-token))]} {
            $Sessions($opts(-token)) destroy
            unset Sessions($opts(-token))
        }
        unset -nocomplain SessionHost($opts(-token)) UsesHeld($opts(-token))
    }

    # ---- XEP-0445 invitations held for a domain (account add_from_uri) ----

    method HoldPreauth {domain token {username ""}} {
        set domain [string tolower $domain]
        set Preauth($domain) [dict create token $token username $username]
        jlog inform "register: an invitation is held for the registration at $domain"
    }

    # The invitation held for the domain, {token T username U}, or "".
    method HeldPreauth {domain} {
        set domain [string tolower $domain]
        if {[info exists Preauth($domain)]} { return $Preauth($domain) }
        return ""
    }

    # ---- certificate answers for a domain being registered at (CERTPIN) ----

    # The domain a JID the host names is registered at: the JID itself when
    # it has no node (what <CertificateUntrusted> carries), else its domain.
    proc DomainOf {jid} {
        set jid [string tolower [string trim $jid]]
        if {[string first @ $jid] >= 0} { return [jid domain $jid] }
        return $jid
    }

    method HeldFor {domain} {
        if {[info exists Held($domain)]} { return $Held($domain) }
        return {}
    }

    # Whether a registration is dialling the JID's domain (account.tcl asks
    # before it refuses a JID no account has).
    method Registering {jid} {
        set domain [DomainOf $jid]
        foreach {tok d} [array get SessionHost] {
            if {$d eq $domain && [info exists Sessions($tok)]} { return 1 }
        }
        return 0
    }

    method HeldRecords {jid} { return [$self HeldFor [DomainOf $jid]] }

    # {host sha256 ...} of the reports emitted for the JID's domain
    # (certificates.tcl shown).
    method ShownRecords {jid} {
        set domain [DomainOf $jid]
        if {[info exists Shown($domain)]} { return $Shown($domain) }
        return {}
    }

    # Hold an answer (a certificates.tcl record) for the host, and dial every
    # session of the domain again with what is held now.
    method Hold {jid host rec} {
        set domain [DomainOf $jid]
        dict set Held($domain) $host $rec
        jlog inform "register: certificate answer for $host held for the registration at $domain"
        $self Redial $domain
    }

    method Unhold {jid host} {
        set domain [DomainOf $jid]
        if {[info exists Held($domain)]} {
            dict unset Held($domain) $host
            if {[dict size $Held($domain)] == 0} { unset Held($domain) }
        }
        unset -nocomplain Asked($domain)
        if {[info exists Shown($domain)]} { dict unset Shown($domain) $host }
    }

    method Redial {domain} {
        unset -nocomplain Asked($domain)
        set overrides [::tacky_cert::overrides [$self HeldFor $domain]]
        foreach {tok d} [array get SessionHost] {
            if {$d eq $domain && [info exists Sessions($tok)]} {
                $Sessions($tok) redial $overrides
            }
        }
    }

    # The answers held for the domain of a new account's JID, handed over
    # once (account.tcl AdoptHeld copies them into the account's store).
    method TakeHeld {jid} {
        set domain [DomainOf $jid]
        set out [$self HeldFor $domain]
        unset -nocomplain Held($domain) Asked($domain) Shown($domain)
        return $out
    }

    # The session's bareconn refused the server's certificate.
    method OnCertificate {token report} {
        if {![info exists SessionHost($token)]} return
        set domain $SessionHost($token)
        set key [::tacky_cert::key xmpp $report]
        set last {}
        if {[info exists Asked($domain)]} { set last $Asked($domain) }
        if {$key in $last && [::tacky_cert::showing [$self ShownRecords $domain] $report]} return
        set Asked($domain) [list {*}[lsearch -all -inline -exact -not $last $key] $key]
        set Shown($domain) [::tacky_cert::remember [$self ShownRecords $domain] $report $SHOWN_MAX]
        $options(-owner) emit account <CertificateUntrusted> -acc $domain \
            -registration 1 -token $token \
            {*}[::tacky_cert::judge [$self HeldFor $domain] xmpp $report]
    }

    # The backend's connection options a pre-authentication stream takes: the
    # user's trust anchors and allow-plain, which every account's connection
    # has too (backend connOptions); the rest name a signed-in client and
    # are not bareconn's. Where it dials is Endpoint's.
    method ConnOptions {} {
        if {$options(-owner) eq ""} { return {} }
        set out {}
        foreach {k v} [$options(-owner) connOptions] {
            if {$k in {-tls-ca -allow-plain}} { lappend out $k $v }
        }
        return $out
    }

    # Where the registration dials, as an account with that host, port, tls,
    # WebSocket URL, proxy, tor and i2p would (account.tcl ValidateFields and
    # endpointOptions): the backend's -connect-host and -connect-port when
    # it names none, and with nothing named at all the domain's SRV records.
    # The route is keyed by the domain, so under Tor a registration rides a
    # circuit of the domain's own.
    method Endpoint {domain host port tls url proxy tor i2p} {
        set row [dict create jid [string tolower $domain] host $host port $port \
            tls $tls websocket_url $url proxy $proxy tor $tor i2p $i2p]
        if {$options(-owner) eq ""} {
            ::tacky::xmpp::proxy::parse $proxy
            set tor [expr {$tor ne "" && $tor}]
            set i2p [expr {$i2p ne "" && $i2p}]
            if {$tor && $i2p} {
                error "Invalid i2p: an account goes through Tor or through I2P, not both"
            }
            set route [expr {$proxy eq "" && !$tor && !$i2p ? ""
                : [::tacky::xmpp::proxy::route $proxy $tor [dict get $row jid] $i2p]}]
            return [list -url $url -connect-host $host -port $port \
                -tls [expr {$tls eq "" ? "starttls" : $tls}] -proxy $route]
        }
        $options(-owner) account ValidateFields [list -port $port -tls $tls -proxy $proxy \
            -tor $tor -i2p $i2p]
        $options(-owner) account endpointOptions $row
    }

    method RequireSession {token} {
        if {![info exists Sessions($token)]} {
            error "No registration session for token \"$token\""
        }
    }

    method session {args} {
        array set opts {-token ""}
        array set opts $args
        $self RequireSession $opts(-token)
        return $Sessions($opts(-token))
    }

    method OnSessionEvent {token event args} {
        # An invitation is spent once it registered an account.
        if {$event eq "<Success>" && [info exists UsesHeld($token)]} {
            unset -nocomplain Preauth($UsesHeld($token))
            unset UsesHeld($token)
        }
        $options(-owner) emit register $event -token $token {*}$args
    }

    # ---- XEP-0077 3.3: a password change answered with a form ----------
    #
    # A server may refuse the plain <username/><password/> change and hand
    # back, in the error, the form it wants instead (FORM_TYPE
    # jabber:iq:register:changepassword: username, old_password, password).
    # The client (client.tcl change_password) fills it from what it knows and
    # sends it once; these two are the protocol half, pure.

    # XEP-0077 §3.3 and §11: a client SHOULD NOT send a password (a change,
    # or a registration's) unless the stream is encrypted and the server's
    # certificate is one it verified. Why the session STATUS (the
    # connection's `status`) is no stream for one, or "" when it is: not
    # encrypted (-allow-plain on a server without STARTTLS), or a
    # certificate accepted only by the user's time-limited exception, whose
    # holder may be anyone on the path; a pinned certificate is verified.
    # The SASL layer keeps the same rule for the
    # sign-in (sasl.tcl R3).
    proc PasswordRefusal {status} {
        # No connection at all reads as encrypted 0: say what it is.
        if {[dict exists $status connected] && ![dict get $status connected]} {
            return "the account is not connected"
        }
        if {![dict getdef $status encrypted 0]} {
            return "the connection to the server is not encrypted, so no password is sent over it"
        }
        if {[dict getdef $status cert_exception 0]} {
            return "the server's certificate is accepted only by an exception, so no password is sent over it; trust the certificate permanently (pin it) first"
        }
        return ""
    }

    # The form an error answer to a password change carries, or "".
    proc PasswordForm {stanza} {
        set x [xsearch $stanza query -ns jabber:iq:register x -ns jabber:x:data -get node]
        if {$x eq "" || [xsearch $x -get @type] ni {form ""}} { return "" }
        return [::tacky::forms::parse $x]
    }

    # The filled form, or an error naming what it wants that we do not have:
    # an old password when none is known, or any other required field.
    proc FillPasswordForm {form username old new} {
        set filled [::tacky::forms::apply $form \
            [dict create username $username old_password $old password $new]]
        set why [::tacky::forms::validate $filled]
        if {$why ne ""} {
            if {$old eq "" && [string match "*required*" $why]} {
                set vars [lmap f [dict get $form fields] { dict get $f var }]
                if {"old_password" in $vars} {
                    error "The server wants the current password to change it"
                }
            }
            error "The server's password change form asks for more: $why"
        }
        return $filled
    }

    # -- XEP-0401 Ad-hoc Account Invitation Generation (since 1.2.0) ------
    #
    # invite runs the account's server's urn:xmpp:invite#invite ad-hoc
    # command and answers the xmpp:<inviter>?roster;preauth=<token>;ibr=y
    # URI it hands back, with which someone without an account registers
    # one on that server (connect -preauth, or account add_from_uri) and is
    # added to the inviter's roster. create_account runs
    # urn:xmpp:invite#create-account, its form filled with -username and
    # -roster (roster-subscription), and answers the
    # xmpp:<user>@<server>?register;preauth=.. URI. Through the account's
    # adhoc module (XEP-0050), so a command the server answers with a form
    # gets it back filled under its session; tacky/xmpp/account/invite.tcl reads
    # the invitation. A refusal (the server lets no one, or only its
    # admins) reaches the caller in words. Nothing is advertised.
    method invite {args} {
        $self RunInvite $args invite {}
    }

    method create_account {args} {
        set values {}
        if {[dict exists $args -username] && [dict get $args -username] ne ""} {
            lappend values username [dict get $args -username]
        }
        if {[dict exists $args -roster] && [dict get $args -roster] ne ""} {
            set r [dict get $args -roster]
            if {![string is boolean -strict $r]} { error "register create_account: -roster is 0 or 1" }
            lappend values roster-subscription [expr {$r ? 1 : 0}]
        }
        $self RunInvite $args create-account $values
    }

    method RunInvite {argv command values} {
        array set opts {-command "" -onerror ""}
        array set opts $argv
        set client [$options(-owner) client $opts(-acc)]
        set domain [jid domain [$client cget -jid]]
        set node [::tacky::invite::CommandNode $command]
        # Who hears a refusal (InviteRefused): the method's name and account
        # beside the caller's two callbacks.
        set onerror [list [expr {$command eq "invite" ? "invite" : "create_account"}] \
            $opts(-acc) $opts(-command) $opts(-onerror)]
        $client adhoc execute -jid $domain -node $node -action execute \
            -command [mymethod OnInviteStage $client $domain $node $values 0 \
                $opts(-command) $onerror] \
            -onerror [mymethod InviteRefused $onerror]
    }

    method OnInviteStage {client domain node values submitted command onerror stage} {
        set status [dict get $stage status]
        set form [dict get $stage form]
        if {$status eq "executing" && !$submitted} {
            set action [expr {"complete" in [dict get $stage actions] ? "complete"
                : [dict get $stage default]}]
            set ex [list -jid $domain -node $node -sessionid [dict get $stage sessionid] \
                -action $action]
            if {$form ne ""} {
                lappend ex -form $form -values $values
            } else {
                lappend ex -values $values
            }
            $client adhoc execute {*}$ex \
                -command [mymethod OnInviteStage $client $domain $node $values 1 $command $onerror] \
                -onerror [mymethod InviteRefused $onerror]
            return
        }
        foreach n [dict get $stage notes] {
            if {[dict get $n type] eq "error"} {
                $self InviteRefused $onerror [dict get $n text]
                return
            }
        }
        set uri [::tacky::invite::uri_of $form]
        if {$status ne "completed" || $uri eq ""} {
            $self InviteRefused $onerror "The server handed out no invitation"
            return
        }
        if {$command ne ""} { {*}$command $uri }
    }

    # A refusal reaches -onerror; with a -command and no -onerror it is an
    # error <MethodError>, as a synchronous error of the call would be
    # (tacky_call), so a caller waiting on -command is never left without
    # an answer (a server without the command, item-not-found, did that).
    method InviteRefused {who text} {
        lassign $who method acc command onerror
        if {$onerror ne ""} {
            {*}$onerror $text
        } elseif {$command ne ""} {
            tacky emit error <MethodError> -module register -method $method \
                -message $text -errorinfo $text -acc $acc
        } else {
            jlog warn "register $method: $text"
        }
    }
}

# tacky_register_session — one registration session (internal)
#
# Owns one bareconn and the current form (a dict) plus its media bytes.
# Contains all the XMPP protocol logic for XEP-0077 in-band registration.

# The proof of work is hashcash.tcl's (::tacky::hashcash), shared with a
# room's challenge (captcha.tcl).

tacky::type tacky_register_session {
    component conn -public conn

    # The domain registered at.
    option -host -default ""
    # Where to dial for it (tacky_register Endpoint; bareconn's options):
    # all empty under starttls, the domain's SRV records.
    option -connect-host -default ""
    option -port -default ""
    option -tls -default starttls
    # A WebSocket endpoint instead; "" dials TCP (bareconn -url).
    option -url -default ""
    # A SOCKS5 proxy in front of the dial (bareconn -proxy): the route
    # tacky_account endpointOptions answers, "" for a registration, which
    # has no account to take one from.
    option -proxy -default ""
    # bareconn options from the backend (tacky_register ConnOptions).
    option -conn-options -default {}
    # The certificate answers held for the domain, and who hears of a
    # refused one (tacky_register's CERTPIN; bareconn's options).
    option -tls-overrides -default {}
    option -oncertificate -default ""
    option -callback -default ""
    # The XEP-0445 invitation token to present, "" for none, and the user
    # name the invitation was for (filled into an empty username field).
    option -preauth -default ""
    option -username -default ""
    # The XEP-0158 challenge to answer when the form offers both: pow or
    # captcha (the header's proof of work or a CAPTCHA).
    option -challenge -default pow

    variable idCounter 0
    # The id of the XEP-0445 <preauth/> in flight, "" when none.
    variable PreauthId ""
    # The ids of the form query and of the submit in flight, "" when none:
    # an answer counts only for the request it names (a stray result while
    # submitting is not a <Success>).
    variable GetId ""
    variable SubmitId ""
    variable headerSent 0
    variable currentForm ""
    # The form as the server sent it (restored), both challenges in it;
    # currentForm is it with the challenge not answered left out.
    variable FullForm ""
    # The challenges FullForm offers ({pow captcha}, either, or none), and
    # the one currentForm answers.
    variable Offered {}
    variable Answering ""
    # The server's pow label and prefix, kept while the captcha is answered.
    variable FullPowLabel ""
    variable mediaBytes {}
    variable submitting 0
    # XEP-0158 SHA-256 hashcash (mod_register_pow): the hex suffix the digest
    # of `<server-jid><counter>` has to end with, and that prefix. Solved here
    # on submit, in slices of the event loop, so the front end never sees the
    # field: the form hands it out as hidden.
    variable PowLabel ""
    variable PowPrefix ""
    variable PowPending ""
    # The caps on the label are hashcash.tcl's (::tacky::hashcash::problem).
    # A solve that outlasts PowDeadlineMs fails the registration instead of
    # holding the CPU for as long as the server likes. PowSolve is the
    # solve's token, "" when none runs.
    typevariable PowDeadlineMs 90000
    variable PowSolve ""

    # A server closes an unauthenticated stream after a while (ejabberd's
    # negotiation_timeout, 120 s), and nothing goes on the wire between the
    # form and the submit, nor while the proof of work is solved (issue #1).
    # The stream's end is then no error: FormLive says the current stream
    # brought the form, Lost that it has ended since, and the submit dials
    # again, asks for the form again and sends the answers (Redialling, with
    # Resubmit the answers held) without the user, unless the new form needs
    # them (DialAgain, Resendable). Once per submit (Retried): a server that
    # closes the stream again before the answers are in is the <Error>
    # ClosedText, as is a dial again that fails.
    variable FormLive 0
    variable Lost 0
    variable Redialling 0
    variable Resubmit {}
    variable Retried 0
    typevariable ClosedText "The server closed the connection, try again"

    # The legacy branch turns a field's var into an element name, so only
    # the XEP-0077 set is allowed through; the server picks these strings.
    # XEP-0158 §3.4's answer fields a person fills in, and the fallback
    # fields that go with them.
    typevariable HumanFields {
        audio_recog ocr picture_q picture_recog qa speech_q speech_recog
        video_q video_recog
    }
    typevariable FallbackFields {captcha-fallback-text captcha-fallback-url}

    constructor {args} {
        $self configurelist $args
    }

    destructor {
        if {$PowSolve ne ""} {
            ::tacky::hashcash::cancel $PowSolve
            set PowSolve ""
        }
        if {[info commands $self.conn] ne ""} {
            $conn close
            $conn destroy
        }
    }

    method connect {} {
        set headerSent 0
        set FormLive 0
        set Lost 0
        install conn using bareconn $self.conn \
            -url $options(-url) -connect-host $options(-connect-host) \
            -port $options(-port) -tls $options(-tls) -proxy $options(-proxy) \
            {*}$options(-conn-options) \
            -tls-overrides $options(-tls-overrides) \
            -oncertificate $options(-oncertificate) \
            -onready [mymethod OnReady] \
            -onstanza [mymethod OnStanza] \
            -ondisconnect [mymethod OnError]
        $conn connect $options(-host)
    }

    # Dial again with other certificate answers (tacky_register Redial): the
    # old stream goes, and the new one asks for the form again, which comes
    # back as a fresh <Form> with what was typed restored.
    method redial {overrides} {
        set options(-tls-overrides) $overrides
        if {$PowSolve ne ""} {
            ::tacky::hashcash::cancel $PowSolve
            set PowSolve ""
        }
        set PowPending ""
        set submitting 0
        set GetId ""
        set SubmitId ""
        set PreauthId ""
        if {[info commands $self.conn] ne ""} {
            $conn close
            $conn destroy
        }
        $self connect
    }

    method form {} {
        if {$currentForm eq ""} {
            error "No registration form available"
        }
        return $currentForm
    }

    method media {args} {
        if {$currentForm eq ""} {
            error "No registration form available"
        }
        set var [dict get $args -var]
        if {[dict exists $mediaBytes $var]} {
            return [dict get $mediaBytes $var]
        }
        return ""
    }

    # The user's submit: once more it may dial again (Retried).
    method submit {args} {
        set values [dict get $args -values]
        if {$currentForm eq ""} {
            error "No registration form available"
        }
        set Retried 0
        if {$Redialling} {
            # Already dialling again for an earlier submit: these answers
            # go instead, once the form is back.
            set Resubmit $values
            return
        }
        if {$Lost} {
            $self DialAgain $values
            return
        }
        $self Submit $values
    }

    # Dial again for answers whose stream has ended (the header of the
    # variables above); the form fetched on the new stream takes them.
    method DialAgain {values} {
        jlog inform "register: the server closed the stream; dialling again to send the form"
        set Retried 1
        $self redial $options(-tls-overrides)
        set Redialling 1
        set Resubmit $values
    }

    # The answers to send in the form fetched again, or "" when it needs the
    # user: a captcha image to read, a required field the answers leave
    # empty, or an answer it no longer has a field for. Its hidden and fixed fields are the server's, the new challenge
    # among them, so what the answers held for those is dropped.
    method Resendable {values} {
        if {[llength [::tacky::forms::mediaMap $currentForm]]
                || [llength [::tacky::forms::unknown $FullForm $values]]} { return "" }
        set out {}
        foreach field [dict get $currentForm fields] {
            set var [dict get $field var]
            if {[dict get $field type] in {hidden fixed} || ![dict exists $values $var]} continue
            dict set out $var [dict get $values $var]
        }
        if {[::tacky::forms::validate [::tacky::forms::apply $currentForm $out]] ne ""} {
            return ""
        }
        return [list ok $out]
    }

    method Submit {values} {
        # An answer the server never asked for has nowhere to go. One for the
        # challenge not answered (Answer) is a field of the server's form.
        set unknown [::tacky::forms::unknown $FullForm $values]
        if {[llength $unknown]} {
            $self FireEvent <Error> -message "The registration form has no field named [join $unknown {, }]; nothing was sent"
            return
        }
        # Before any proof of work: one solved for a submit the stream
        # cannot carry is wasted.
        if {[dict exists $values password] && [dict get $values password] ne ""} {
            set why [::tacky_register::PasswordRefusal [$conn status]]
            if {$why ne ""} {
                $self FireEvent <Error> -message "Registration refused: $why"
                return
            }
        }
        if {$PowLabel ne "" && ![dict exists $values SHA-256]} {
            # The answer is computed, not typed: hold the submit until the
            # digest matches, then come back here with it filled in.
            if {$PowPending ne ""} return
            set PowPending $values
            $self FireEvent <Progress> -message "Solving the server's proof of work"
            set PowSolve [::tacky::hashcash::solve $PowPrefix $PowLabel $PowDeadlineMs \
                [mymethod PowSolved] [mymethod PowFailed]]
            return
        }
        set filled [::tacky::forms::apply $currentForm $values]
        set submitting 1
        set id [incr idCounter]
        set SubmitId reg-$id

        # Back the way it came: a data form, or the legacy elements
        # (forms.tcl toRegister).
        set query [::tacky::forms::toRegister $filled]
        $conn writeStanza [j iq -type set -id reg-$id { j #as-is $query }]
    }

    # The proof of work is solved (hashcash.tcl): the held submit goes on
    # with it filled in.
    method PowSolved {solution} {
        set PowSolve ""
        if {$PowPending eq "" || $currentForm eq ""} { set PowPending ""; return }
        set values $PowPending
        set PowPending ""
        dict set values SHA-256 $solution
        $self Submit $values
    }

    method PowFailed {why} {
        set PowSolve ""
        set PowPending ""
        lassign $why kind detail
        if {$kind eq "deadline"} {
            $self FireEvent <Error> -message "The server's proof of work was not solved within $detail seconds; registration abandoned"
        } else {
            $self FireEvent <Error> -message "The server's proof-of-work challenge is malformed: $detail"
        }
    }

    # --- Internal handlers ---

    # The stream is open and the server's <features/> is about to arrive
    # through OnStanza; the header exchange itself is the connection layer's.
    method OnReady {} {
        set headerSent 1
    }

    method OnStanza {stanza} {
        set tag [dict get $stanza tag]
        switch -- $tag {
            features {
                $self HandleFeatures $stanza
            }
            default {
                $self HandleIqResponse $stanza
            }
        }
    }

    # The stream feature is <register xmlns='http://jabber.org/features/iq-register'/>
    # (XEP-0077 4); a <register/> in any other namespace is not it.
    #
    # XEP-0445 (the header): with an invitation and a server that takes them
    # (<register xmlns='urn:xmpp:ibr-token:0'/>), the token goes first and
    # the form is asked for once it is accepted. Such a server may leave the
    # iq-register feature out while registration is closed to the rest.
    method HandleFeatures {stanza} {
        set regFeature [xsearch $stanza register -ns http://jabber.org/features/iq-register -get node]
        set tokenFeature [xsearch $stanza register -ns urn:xmpp:ibr-token:0 -get node]
        if {$options(-preauth) ne ""} {
            if {$tokenFeature ne ""} {
                # The token stands for an account as a password does
                # (XEP-0445 §7): the same stream rule (PasswordRefusal).
                set why [::tacky_register::PasswordRefusal [$conn status]]
                if {$why ne ""} {
                    $self FireEvent <Error> -message "The invitation was not sent: [string map {"no password is sent" "no invitation is sent"} $why]"
                    return
                }
                set PreauthId pars-[incr idCounter]
                $conn writeStanza [j iq -type set -to $options(-host) -id $PreauthId {
                    j preauth -ns urn:xmpp:pars:0 -token $options(-preauth)
                }]
                return
            }
            jlog inform "register: $options(-host) does not take invitations (no urn:xmpp:ibr-token:0); registering without the token"
        }
        if {$regFeature eq ""} {
            if {$tokenFeature ne ""} {
                $self FireEvent <Error> -message "This server registers new accounts only by invitation"
            } else {
                $self FireEvent <Error> -message "Server does not support in-band registration"
            }
            return
        }
        $self QueryForm
    }

    method QueryForm {} {
        set id [incr idCounter]
        set GetId reg-$id
        $conn writeStanza [j iq -type get -id reg-$id {
            j query -ns jabber:iq:register
        }]
    }

    method HandleIqResponse {stanza} {
        if {[dict get $stanza tag] ne "iq"} return
        lassign [xsearch $stanza -get {@type @id @from}] type id from
        if {$type ni {result error}} return
        # Only the server answers here: no from, or the domain dialled,
        # compared as every JID is (jid compared: without case, an IDN
        # domain in either spelling).
        if {$from ne "" && ([catch {jid compared $from} f] || [catch {jid compared $options(-host)} h]
                || $f ne $h)} {
            jlog debug "register: answer from $from, not the server; ignored"
            return
        }
        # And only to what was asked: the submit's id, else the query's,
        # else the invitation's.
        if {$id ne "" && $id eq $PreauthId} {
            set PreauthId ""
            if {$type eq "result"} {
                $self QueryForm
                return
            }
        } elseif {$id ne "" && $id eq $SubmitId} {
            set SubmitId ""
            set submitting 0
            if {$type eq "result"} {
                $self FireEvent <Success>
                return
            }
        } elseif {$id ne "" && $id eq $GetId} {
            set GetId ""
            if {$type eq "result"} {
                set query [xsearch $stanza query -ns jabber:iq:register -get node]
                if {$query eq ""} {
                    return
                }
                $self HandleRegForm $query
                return
            }
        } else {
            jlog debug "register: unrequested answer id '$id'; ignored"
            return
        }

        switch -- $type {
            error {
                set err [stanza_error $stanza]
                set errText [dict get $err text]
                if {$errText eq ""} {
                    set errText [dict get $err condition]
                    if {$errText eq "unknown"} {
                        set errText "Registration failed"
                    }
                }
                $self FireEvent <Error> -message $errText {*}[::tacky::xmpp::refusal::flags $stanza]
            }
        }
    }

    method HandleRegForm {queryNode} {
        # The data form, else the legacy fields (XEP-0077 3.1) made into one:
        # forms.tcl's, shared with a service's registration (search.tcl).
        set form [::tacky::forms::registerForm $queryNode]

        if {[llength [dict get $form fields]] == 0} {
            # No in-band fields; server may redirect to a web page via OOB
            set url [string trim [xsearch $queryNode x -ns jabber:x:oob url -get body]]
            if {$url ne ""} {
                $self FireEvent <Error> -message "This server requires web registration at $url"
            } else {
                set instr [string trim [xsearch $queryNode instructions -get body]]
                $self FireEvent <Error> -message [if {$instr ne ""} {string cat $instr} else {string cat "Server offered no registration fields"}]
            }
            return
        }

        if {$currentForm ne ""} {
            set form [::tacky::forms::restore $currentForm $form]
        } elseif {$options(-username) ne ""} {
            # The account the invitation was for (XEP-0445's user@domain form).
            set fields {}
            foreach field [dict get $form fields] {
                if {[dict get $field var] eq "username" && [dict get $field value] eq ""} {
                    dict set field value [list $options(-username)]
                }
                lappend fields $field
            }
            dict set form fields $fields
        }
        # The hashcash field is ours to answer, not the user's: remembered,
        # and hidden from the form the front end draws. Its label is the
        # suffix; the prefix is the server JID the form names in `from`.
        set PowLabel ""
        set PowPrefix ""
        set PowPending ""
        set fields {}
        set fromValue ""
        foreach field [dict get $form fields] {
            if {[dict get $field var] eq "from"} {
                set fromValue [lindex [dict get $field value] 0]
            }
        }
        foreach field [dict get $form fields] {
            if {[dict get $field var] eq "SHA-256"} {
                set label [dict get $field label]
                # The prefix is what the digest proves: one naming another
                # JID than the server asked is someone else's proof of work
                # to have us solve and relay (captcha.tcl PowPinned). It may
                # carry a resource, which is hashed as it came.
                if {$label ne "" && $fromValue ne ""
                        && ([catch {jid norm [jid bare $fromValue]} pinned]
                            || $pinned ne [jid norm $options(-host)])} {
                    $self FireEvent <Error> -message "The server's proof-of-work challenge names another server ($fromValue)"
                    return
                }
                if {$label ne ""} {
                    set why [::tacky::hashcash::problem $label \
                        [if {$fromValue ne ""} {string cat $fromValue} else {string cat $options(-host)}]]
                    if {$why ne ""} {
                        $self FireEvent <Error> -message "The server's proof-of-work challenge is $why"
                        return
                    }
                }
                set PowLabel [string tolower $label]
                set PowPrefix [if {$fromValue ne ""} {string cat $fromValue} else {string cat $options(-host)}]
                dict set field type hidden
                dict set field required 0
            }
            lappend fields $field
        }
        dict set form fields $fields
        set FullForm $form
        set FullPowLabel $PowLabel
        set Offered {}
        set vars [lmap f [dict get $form fields] { dict get $f var }]
        if {$PowLabel ne ""} { lappend Offered pow }
        foreach v $vars {
            if {$v in $HumanFields} { lappend Offered captcha; break }
        }
        $self Answer
        set mediaBytes {}
        set FormLive 1

        if {$Redialling} {
            set Redialling 0
            set resend [$self Resendable $Resubmit]
            set Resubmit {}
            if {$resend ne ""} {
                $self Submit [lindex $resend 1]
                return
            }
            jlog inform "register: the form fetched again asks the user again"
        }

        # Extract inline BOB <data> elements and push media data.
        # Collect media vars first, then emit <Form> before <MediaReady>
        # so the GUI creates the form widget before requesting media data
        # via async callbacks.
        set mediaFields [::tacky::forms::mediaMap $currentForm]
        set readyVars {}
        foreach dataNode [xsearch $queryNode data -ns urn:xmpp:bob] {
            set cid [xsearch $dataNode -get @cid]
            if {[dict exists $mediaFields $cid]} {
                set var [dict get $mediaFields $cid]
                # Decoded here: callers get image bytes, and the JSON wire
                # re-encodes them once. Strictly, capped, and only when the
                # bytes hash to their cid (::tacky::bob::check): the lax
                # tcllib decode took anything, of any size.
                if {[catch {::tacky::bob::check $cid [dict get $dataNode body] [form_media_max]} bytes]} {
                    continue
                }
                dict set mediaBytes $var $bytes
                lappend readyVars $var
            }
        }

        # Every image the form carries is kept, also one of a challenge
        # not answered now, for a set_challenge later.
        foreach dataNode [xsearch $queryNode data -ns urn:xmpp:bob] {
            set cid [xsearch $dataNode -get @cid]
            set full [::tacky::forms::mediaMap $FullForm]
            if {[dict exists $full $cid] && ![dict exists $mediaBytes [dict get $full $cid]]} {
                if {![catch {::tacky::bob::check $cid [dict get $dataNode body] [form_media_max]} bytes]} {
                    dict set mediaBytes [dict get $full $cid] $bytes
                }
            }
        }

        $self FireEvent <Form> -challenges $Offered -challenge $Answering

        foreach var $readyVars {
            $self FireEvent <MediaReady> -var $var
        }
    }

    # currentForm from FullForm for the challenge to answer: the one asked
    # for when offered, else the one offered, the other's fields left out.
    method Answer {} {
        set want $options(-challenge)
        if {$want in $Offered} {
            set Answering $want
        } elseif {[llength $Offered]} {
            set Answering [lindex $Offered 0]
        } else {
            set Answering ""
        }
        set drop {}
        if {$Answering eq "pow"} { set drop [concat $HumanFields $FallbackFields] }
        if {$Answering eq "captcha"} { set drop SHA-256 }
        set form $FullForm
        dict set form fields [lmap f [dict get $FullForm fields] {
            if {[dict get $f var] in $drop} continue
            set f
        }]
        set PowLabel [if {$Answering eq "pow"} {string cat $FullPowLabel}]
        set currentForm $form
    }

    # The host's choice of the other challenge (tacky_register set_challenge).
    method set_challenge {challenge} {
        if {$FullForm eq ""} { error "No registration form available" }
        if {$challenge ni {pow captcha}} {
            error "set_challenge: the challenge is pow or captcha, not \"$challenge\""
        }
        if {$challenge ni $Offered} {
            error "The server's form offers no [expr {$challenge eq "pow" ? "proof of work" : "CAPTCHA"}]"
        }
        if {$PowPending ne ""} { error "The proof of work is being solved; wait for the answer" }
        set options(-challenge) $challenge
        $self Answer
        $self FireEvent <Form> -challenges $Offered -challenge $Answering
        foreach {cid var} [::tacky::forms::mediaMap $currentForm] {
            if {[dict exists $mediaBytes $var]} { $self FireEvent <MediaReady> -var $var }
        }
    }

    # The stream ended (the variables' header, issue #1): an error before the
    # form, as the transport said it; after it, nothing while the form is
    # merely open, a dial again while the proof of work is being solved
    # (the challenge may be the stream's, so the new form's is solved), and
    # ClosedText when the submit's answer, or the form asked for again, can
    # no longer come.
    method OnError {msg} {
        if {$Redialling} {
            jlog warn "register: dialling again failed: $msg"
            set Lost 1
            $self FireEvent <Error> -message $ClosedText
            return
        }
        if {!$FormLive} {
            $self FireEvent <Error> -message $msg
            return
        }
        set FormLive 0
        set Lost 1
        if {$PowPending ne ""} {
            set values $PowPending
            if {$PowSolve ne ""} {
                ::tacky::hashcash::cancel $PowSolve
                set PowSolve ""
            }
            set PowPending ""
            if {$Retried} {
                jlog warn "register: the server closed the stream again while solving: $msg"
                $self FireEvent <Error> -message $ClosedText
                return
            }
            $self DialAgain $values
            return
        }
        if {$SubmitId ne ""} {
            set SubmitId ""
            set submitting 0
            jlog warn "register: the server closed the stream before answering the submit: $msg"
            $self FireEvent <Error> -message $ClosedText
            return
        }
        jlog inform "register: the server closed the stream while the form is open ($msg); the submit dials again"
    }

    method FireEvent {event args} {
        if {$event eq "<Error>"} {
            set Redialling 0
            set Resubmit {}
        }
        if {$options(-callback) ne ""} {
            {*}$options(-callback) $event {*}$args
        }
    }
}
