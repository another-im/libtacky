# tacky_transfer -- the bytes of an HTTP transfer, moved outside Tacky.
#
# Tacky decides which URL to fetch or fill and when, holds the XEP-0454 key,
# decrypts, keeps the rows and reports progress (file.tcl). This object
# offers file.tcl and http.tcl one call, `request`, and
# answers it through one of four backends, the backend's `-transfer` option:
#
#   builtin  the default. Tacky moves the bytes
#            itself: the Tcl HTTP library tacky::http (tacky/http),
#            dialing over tacky::core::net::socket::connect (the stream
#            core's resolve and connect) and, for https, wrapping the
#            channel in tacky::core::net::tls -- the same rustls, the same
#            platform roots and the same user anchor as the XMPP
#            connection -- one client handle, its transfers running side
#            by side, each an event-driven state machine on the
#            interpreter's own loop. No host stack, no child, no OpenSSL
#            anywhere.
#   host     The transfer is handed to the host program as the
#            event `file <Transfer>` and the host moves the bytes with its own
#            HTTP stack and trust store (QNetworkAccessManager, the GTK
#            backend's client, URLSession, the page's fetch), answering with
#            the notifies `file transfer_progress` and `file transfer_done`;
#            `file <TransferCancel>` withdraws one. A host that never answers
#            is a hung transfer, so the -timeout fires here too. Kept for a
#            host that insists on its own stack (the iOS URLSession code);
#            no shipped client uses it since 0.17.
#   memory   the browser worker (1.0.1): what is answered in memory -- a
#            GET without -file, a POST with -body: OAuth's metadata, client
#            registration, token and ejabberd's page probe -- goes to the
#            host as with `host`, the page's fetch moving it; a transfer of
#            a file fails at once as with `none`, the page keeping its own
#            seam for those. Since 1.3.0 a backend made with
#            `-transfer-sealed 1` (this object's -sealed-files) hands the
#            host a sealed transfer of a file too (-sealed 1, below): the
#            event names the file in Tacky's own file system, which the
#            host reads for a PUT and writes a GET's body to.
#   none     every request fails at once with "no transfer backend": a
#            browser worker whose page answers no `file <Transfer>`, and
#            keeps its own seam (message upload_slot and its own fetch).
#
#   $transfer request -method GET|PUT|POST -url U ?-file PATH? ?-body TEXT? \
#       ?-type MIME? ?-headers {name value ...}? ?-timeout MS? ?-max-bytes N? \
#       ?-progress CMD? ?-redirect-allowed CMD? ?-acc JID? ?-public 0|1? \
#       ?-sealed 0|1? ?-offset N? ?-if-range V? ?-route R? \
#       ?-secret-body 0|1? ?-signin 0|1? -command CMD
#                                                             -> a token
#   $transfer cancel $token       stops it; -command runs with error/cancelled
#   $transfer forget $token       stops it silently (a module's destructor)
#   $transfer Admit JID ?SIGNIN?  an error when a request of JID's is refused
#
# -progress is called as `{*}$CMD $token $received $total` (total 0 while
# unknown), a few times a second at most. -command is called once as
# `{*}$CMD $token $result`, $result a dict {status ok|error code N message
# TEXT error TEXT ?retry_after S?}: `ok` with the HTTP status of a completed exchange, any
# status (the caller judges 2xx; a 429 or 503's Retry-After in seconds as
# `retry_after`, when the backend says), `error` with code 0 for anything that did
# not complete (no route, TLS, timeout, cancel, the limit, a host that
# refused). A GET with -file writes its body there and never to memory; a
# GET without -file, and any POST, keeps the answer in memory (a mebibyte at
# most) and the result carries it as `body`. A PUT or POST reads -file with
# Content-Length; either may send -body, a text, instead. On error
# the file may be partial and the caller deletes it. -max-bytes stops a
# response whose Content-Length or received count passes it, with "too
# large"; 0 is no limit.
#
# -offset N (a GET with -file) resumes a download whose first N bytes are
# at -file already: the builtin client asks `Range: bytes=N-` with -if-range
# as If-Range (tacky/http's spec `offset`, `if_range`): a 206 appends from
# N, a 200 rewrites the file from its start, any other answer leaves the
# file as it was. The other backends cannot ask for a range: there the
# offset is dropped and the file written from its start, as a 200 would.
# The error result (a cancel's and a timeout's too) of a GET with -file
# whose 200 or 206 began writing the file carries `validator` (the If-Range
# of a later resume: a strong ETag or a Last-Modified, "" for neither) and
# `offset` (where its bytes begin: N for a 206, 0 for a 200): the file then
# holds a resumable start of the body. A 206's result carries them too, and
# `length`, the whole body's length when an answer said it, as a 416's
# does (its Content-Range). Only the builtin backend reports these.
#
# -public 1 makes the transfer one to the public internet only (tacky/http's
# `public`: https, no proxy, no address of this device or a private,
# link-local or unique-local network, a redirect's neither); only the
# builtin backend can keep that, so another refuses it at once, and an
# account with a proxy has it refused by the dial.
#
# -sealed 1 says the file is ciphertext Tacky made or will open itself (a
# Megolm or Matrix EncryptedFile: matrix.tcl's upload, file.tcl's GET of a
# url carrying its key), the key never with it, so a host may move it where
# it moves no other file: under `memory` with -sealed-files 1 it goes to the
# host as with `host`; the other backends ignore it. Its rules are the host
# backend's: -public and an account's proxy refused, the redirect judged by
# the caller from done's `url`.
#
# -secret-body 1 says the body is a secret, -body or the -file of a PUT or
# POST (tacky/http's `secret_body`; without it a -body is looked at for an
# OAuth secret, a -file never): kept
# from a redirect's other origin and from a certificate only an exception let
# through. Only the builtin backend can keep that: elsewhere the host's fetch
# makes the request by its own rules.
#
# -redirect-allowed is called as `{*}$CMD $url` with each redirect's
# resolved URL before it is followed, and a false answer ends the transfer
# with error "redirect refused: URL" having dialed nothing there; the answer
# `public` follows it and makes the transfer -public 1 from that hop on. Only the
# builtin backend can ask before following; the host backend's event has no
# way to say it, so there the caller judges the `url` done reports.
#
# -acc names the account the transfer is for (file.tcl passes its own). With
# the builtin backend it brings the certificates that account's user
# accepted although they do not verify (CERTPIN, account.tcl) to the TLS of
# the host they were accepted for, and a certificate the transfer's TLS
# refuses is reported as that account's `account <CertificateUntrusted>`
# (source https) beside the transfer's error. Without it the request is the
# installation's (`http request`: the SSO broker), and
# the certificates excused are the installation's list (setting.tcl's
# trust_certificate and ignore_certificate_errors), a refusal reported as
# `setting <CertificateUntrusted>`.
#
# With -acc, the transfer also takes that account's route (account.tcl
# ProxyRoute, proxy.tcl): an account with a proxy, Tor or I2P has every dial of
# the transfer, its redirects' too, go through that SOCKS5 proxy (the spec's
# `proxy`, tacky::http's), the host named to it. The host backend cannot be
# made to, so there such a transfer is refused ("the account's proxy cannot
# carry the host's transfer") rather than sent around the proxy.
#
# A disabled account dials nothing, HTTP included (since 1.5.0): a request
# with its -acc is refused here (Admit), before a name is looked up, a socket
# opened or a <Transfer> handed out, with errorcode {TACKY ACCOUNT DISABLED};
# one with the -acc of an account that is not there too ({TACKY ACCOUNT
# UNKNOWN}), as it would go around the route that account had. What is on the
# device already is answered by its module before it asks here. Every HTTP
# exchange of an account goes through `request`, so
# no module has to ask. -signin 1 (account.tcl's OAuth sign-in alone) is what
# the user asks for on the way to enabling the account: made all the same, by
# the account's route.
#
# -ca-file is a PEM bundle trusted beside the platform's roots (never instead
# of them: the HTTPS-trust rule of 2026-09-23): the builtin client adds it to
# its pool and the host gets it as `ca_file` on the event, to add to its own
# configuration or, on a platform whose store is the platform's, to ignore.
#
# Every frame of the host backend, as tackyd-json carries it:
#
#   file <Transfer>       id method url path type headers timeout_ms
#                         max_bytes ca_file
#   file <TransferCancel> id
#   file transfer_progress id received total        (a notify from the host)
#   file transfer_done    id status error ?url? ?retry_after?
#                         (status 0 when none; url the one that answered,
#                         if known; retry_after a 429 or 503's Retry-After
#                         in seconds, since 1.2.11)

# The builtin backend's client is tacky::http::* (tacky/http, Tcl; the
# engine tacky::core::net::http in tacky/core/net until 2026-10-08),
# dialing over tacky::core::net::socket::connect (the stream core's
# resolve, happy eyeballs and deadline); for https it wraps the channel in
# tacky::core::net::tls (the TLS channel over tacky-core's rustls, the
# XMPP connection's roots and anchors), loaded at the first dial only.
package require tacky::http

# Where this file is, for finding a checkout's dist/ (snit compiles the type
# body in an interpreter of its own, where [info script] is empty).
set ::tacky_transfer_dir [file dirname [file normalize [info script]]]

tacky::type tacky_transfer {
    option -owner -default ""
    # builtin | host | memory | none (the backend's -transfer).
    option -backend -default builtin -readonly yes
    option -ca-file -default ""
    # Under `memory`: 1 when the host moves sealed files too (the backend's
    # -transfer-sealed).
    option -sealed-files -default 0 -readonly yes

    typevariable DEFAULT_TIMEOUT_MS 60000
    # The builtin client has the same clock and reports first; ours is the
    # backstop for a transfer thread that never answered.
    typevariable BUILTIN_GRACE_MS 2000

    variable Transfers -array {}
    variable Seq 0
    # The builtin backend's client (tacky::http::open), made on the first
    # request: a backend that transfers nothing opens nothing.
    variable Http ""

    constructor {args} {
        $self configurelist $args
        if {$options(-backend) ni {builtin host memory none}} {
            error "-transfer must be builtin, host, memory or none, got \"$options(-backend)\""
        }
        if {![string is boolean -strict $options(-sealed-files)]} {
            error "-transfer-sealed must be 0 or 1, got \"$options(-sealed-files)\""
        }
    }

    destructor {
        foreach tok [array names Transfers] { catch {$self forget $tok} }
        if {$Http ne ""} { catch {tacky::http::close $Http} }
    }

    method backend {} { return $options(-backend) }

    method HttpClient {} {
        if {$Http eq ""} {
            set Http [tacky::http::open -command [mymethod OnHttpEvents]]
        }
        return $Http
    }

    method request {args} {
        array set o [list -method "" -url "" -file "" -body "" -type "" -headers {} \
            -timeout $DEFAULT_TIMEOUT_MS -max-bytes 0 -progress "" -command "" \
            -redirect-allowed "" -acc "" -public 0 -sealed 0 -offset 0 -if-range "" -route "" -secret-body 0 -signin 0]
        foreach {k v} $args {
            if {![info exists o($k)]} { error "transfer request: unknown option $k" }
            set o($k) $v
        }
        $self Admit $o(-acc) $o(-signin)
        if {$o(-method) ni {GET PUT POST}} { error "transfer request: -method must be GET, PUT or POST" }
        foreach k {-url -command} {
            if {$o($k) eq ""} { error "transfer request: $k is required" }
        }
        if {$o(-method) eq "GET" && $o(-body) ne ""} { error "transfer request: a GET carries no -body" }
        if {$o(-method) eq "PUT" && $o(-file) eq "" && $o(-body) eq ""} {
            error "transfer request: a PUT needs -file or -body"
        }
        if {$o(-file) ne "" && $o(-body) ne ""} { error "transfer request: -file and -body are exclusive" }
        if {![string is integer -strict $o(-timeout)] || $o(-timeout) < 0} {
            error "transfer request: -timeout must be a non-negative integer (ms)"
        }
        if {![string is integer -strict $o(-max-bytes)] || $o(-max-bytes) < 0} {
            error "transfer request: -max-bytes must be a non-negative integer"
        }
        if {[llength $o(-headers)] % 2} {
            error "transfer request: -headers must be a list of NAME VALUE pairs"
        }
        foreach {n v} $o(-headers) {
            if {[string match "*\[\r\n\]*" $n] || [string match "*\[\r\n\]*" $v]} {
                error "transfer request: a header name or value must not contain CR or LF"
            }
        }
        if {![string is boolean -strict $o(-sealed)]} {
            error "transfer request: -sealed must be a boolean"
        }
        if {![string is wideinteger -strict $o(-offset)] || $o(-offset) < 0} {
            error "transfer request: -offset must be a non-negative integer"
        }
        if {$o(-offset) > 0 && ($o(-method) ne "GET" || $o(-file) eq "")} {
            error "transfer request: -offset needs a GET with -file"
        }
        if {$options(-backend) eq "none"
                || ($options(-backend) eq "memory" && $o(-file) ne ""
                    && !([string is true $o(-sealed)] && [string is true -strict $options(-sealed-files)]))} {
            error "no transfer backend"
        }
        if {![string is boolean -strict $o(-public)]} {
            error "transfer request: -public must be a boolean"
        }
        if {![string is boolean -strict $o(-secret-body)]} {
            error "transfer request: -secret-body must be a boolean"
        }
        if {$o(-public) && $options(-backend) ne "builtin"} {
            error "a public-only transfer needs the builtin transfer backend"
        }
        set route [$self ProxyRoute $o(-acc)]
        # -route: the proxy route of a request of no account that will be
        # one's (account.tcl's OAuth sign-in of an account not made yet,
        # since 1.3.8, and `http request`'s -proxy, since 1.5.0); an
        # account's own route outranks it.
        if {$o(-acc) eq "" && $o(-route) ne ""} { set route $o(-route) }
        if {$route ne "" && $options(-backend) ne "builtin"} {
            error "[expr {$o(-acc) eq "" ? "a" : "the account's"}] proxy cannot carry the host's transfer"
        }
        if {$o(-method) in {PUT POST} && $o(-file) ne "" && ![file readable $o(-file)]} {
            error "transfer request: -file is not readable: $o(-file)"
        }
        set tok t[incr Seq]
        # `memory`: the answer comes back in the result rather than on disk
        # -- a POST's always (a file is what it sends, never where its
        # answer goes), a GET's without -file.
        set Transfers($tok) [dict create progress $o(-progress) command $o(-command) \
            timer "" done 0 \
            memory [expr {$o(-method) eq "POST" || ($o(-method) eq "GET" && $o(-file) eq "")}] \
            acc $o(-acc)]
        set spec [dict create id $tok method $o(-method) url $o(-url) path $o(-file) \
            type $o(-type) headers $o(-headers) body $o(-body) timeout_ms $o(-timeout) \
            max_bytes $o(-max-bytes) ca_file $options(-ca-file)]
        # The clock first: a backend that refuses at once (a builtin client
        # that cannot start) completes the request from inside the call below, and
        # nothing may touch the token after that.
        set grace [expr {$options(-backend) eq "builtin" ? $BUILTIN_GRACE_MS : 0}]
        if {$o(-timeout) > 0} {
            dict set Transfers($tok) timer \
                [tacky::clock after [expr {$o(-timeout) + $grace}] [mymethod OnTimeout $tok]]
        }
        switch -- $options(-backend) {
            builtin {
                if {$o(-offset) > 0} {
                    dict set spec offset $o(-offset)
                    dict set spec if_range $o(-if-range)
                }
                dict set spec tls_overrides [$self TlsOverrides $o(-acc)]
                dict set spec proxy $route
                dict set spec public [string is true $o(-public)]
                dict set spec secret_body [string is true $o(-secret-body)]
                # A refusal here (a bad URL, no thread) completes the request
                # through its callback like any other failure, and from the
                # event loop rather than from inside this call, so the
                # caller holds the token before it hears of the outcome.
                # The rule is a command prefix, the builtin client's alone:
                # never part of the spec a host receives as an event.
                if {$o(-redirect-allowed) ne ""} {
                    dict set spec redirect_allowed $o(-redirect-allowed)
                }
                if {[catch {tacky::http::start [$self HttpClient] $spec} err]} {
                    tacky::clock after 0 [mymethod done -id $tok -status 0 -error $err]
                }
            }
            default {
                $options(-owner) emit file <Transfer> {*}[concat {*}[lmap {k v} $spec {list -$k $v}]]
            }
        }
        return $tok
    }

    method cancel {tok} {
        if {![info exists Transfers($tok)]} return
        set info [$self Withdraw $tok]
        $self Finish $tok [dict merge [dict create status error code 0 message cancelled \
            error cancelled] $info]
    }

    # Whether a request of account $acc may be made (the header's rule). ""
    # is the installation's own.
    method Admit {acc {signin 0}} {
        if {$acc eq "" || [string is true -strict $signin]} return
        if {![$options(-owner) account exists -acc $acc]} {
            return -code error -errorcode {TACKY ACCOUNT UNKNOWN} "no such account: $acc"
        }
        if {![$options(-owner) account get -acc $acc -field enabled]} {
            return -code error -errorcode {TACKY ACCOUNT DISABLED} "account disabled"
        }
    }

    method forget {tok} {
        if {![info exists Transfers($tok)]} return
        $self Withdraw $tok
        catch {tacky::clock after cancel [dict get $Transfers($tok) timer]}
        unset Transfers($tok)
    }

    # Stops the transfer where it runs; the builtin client answers what the
    # file holds (its cancel's `validator`, `offset`, `length`), {} else.
    method Withdraw {tok} {
        set info {}
        switch -- $options(-backend) {
            builtin {
                if {$Http ne "" && [catch {tacky::http::cancel $Http $tok} info]} { set info {} }
            }
            host - memory { catch {$options(-owner) emit file <TransferCancel> -id $tok} }
        }
        return [dict filter $info key validator offset length]
    }

    method OnTimeout {tok} {
        if {![info exists Transfers($tok)]} return
        dict set Transfers($tok) timer ""
        set info [$self Withdraw $tok]
        $self Finish $tok [dict merge [dict create status error code 0 message timeout \
            error timeout] $info]
    }

    # --- the answers, from the host's notifies or the builtin client -------

    method progress {args} {
        array set o {-id "" -received 0 -total 0}
        array set o $args
        set tok $o(-id)
        if {![info exists Transfers($tok)]} return
        set cmd [dict get $Transfers($tok) progress]
        if {$cmd eq ""} return
        {*}$cmd $tok $o(-received) $o(-total)
        return
    }

    # -url is the URL that answered -- the request's, or the last redirect
    # followed (the builtin client reports it; a host may) -- and rides in
    # the result as `url` when known, so a caller with a rule about hosts
    # judges the host that answered (landing.tcl OnDownloaded).
    # -retry_after is a 429 or 503's Retry-After in seconds (the builtin
    # client's, or the host's), and rides as `retry_after` (landing.tcl
    # OnDownloaded waits it).
    # -validator, -offset and -length are the builtin client's word on the
    # file (the request's header: what a resume needs), carried on the
    # result whichever way it ended.
    method done {args} {
        array set o {-id "" -status 0 -error "" -body "" -url "" -retry_after ""}
        array set o $args
        set tok $o(-id)
        if {![info exists Transfers($tok)]} return
        if {$o(-error) eq ""} {
            set result [dict create status ok code $o(-status)]
            if {[dict get $Transfers($tok) memory]} { dict set result body $o(-body) }
            if {$o(-url) ne ""} { dict set result url $o(-url) }
            if {[string is entier -strict $o(-retry_after)]} { dict set result retry_after $o(-retry_after) }
        } else {
            set result [dict create status error code 0 message $o(-error) error $o(-error)]
        }
        # Only where a caller needs them: an error (the file may be
        # resumed), a 206 (where it continued), a 416 (the length).
        if {$o(-error) ne "" || $o(-status) in {206 416}} {
            foreach k {validator offset length} {
                if {[info exists o(-$k)]} { dict set result $k $o(-$k) }
            }
        }
        $self Finish $tok $result
        return
    }

    # The builtin client's events, a list per wakeup, on this thread.
    method OnHttpEvents {handle events} {
        foreach ev $events {
            switch -- [dict get $ev type] {
                progress { $self progress -id [dict get $ev id] \
                    -received [dict get $ev received] -total [dict get $ev total] }
                done {
                    if {[dict exists $ev certificate]} {
                        $self CertificateRefused [dict get $ev id] [dict get $ev certificate]
                    }
                    set resume {}
                    foreach k {validator offset length} {
                        if {[dict exists $ev $k]} { lappend resume -$k [dict get $ev $k] }
                    }
                    $self done -id [dict get $ev id] -status [dict get $ev status] \
                        -error [dict get $ev error] -body [dict get $ev body] \
                        -url [dict getdef $ev url ""] -retry_after [dict getdef $ev retry_after ""] \
                        {*}$resume
                }
            }
        }
    }

    # The account's route (account.tcl ProxyRoute): "" for the
    # installation's requests, for an account that is not there (or no
    # account component: a backend before unlock) and for one that dials
    # directly. An account whose route cannot be made raises, and the
    # transfer is refused with it: answering "" would send it around the
    # proxy the user asked for.
    method ProxyRoute {acc} {
        if {$acc eq ""} { return "" }
        if {[catch {$options(-owner) account exists -acc $acc} exists] || !$exists} {
            return ""
        }
        return [$options(-owner) account ProxyRoute $acc]
    }

    # The account's pins and exceptions, {} when there is no such account
    # (or no account component: a backend before unlock); with no account the
    # installation's (setting.tcl), {} when there is no store yet.
    method TlsOverrides {acc} {
        if {$acc eq ""} {
            set rc [catch {$options(-owner) setting TlsOverrides} out]
        } else {
            set rc [catch {$options(-owner) account TlsOverrides $acc https} out]
        }
        if {$rc} { return {} }
        return $out
    }

    # The builtin client's TLS refused a certificate on a transfer of an
    # account: that account's user is asked (account.tcl CertificateRejected).
    method CertificateRefused {tok report} {
        if {![info exists Transfers($tok)]} return
        set acc [dict get $Transfers($tok) acc]
        if {$acc eq ""} {
            set rc [catch {$options(-owner) setting CertificateRejected https $report} err]
        } else {
            set rc [catch {$options(-owner) account CertificateRejected $acc https $report} err]
        }
        if {$rc} {
            jlog warn "transfer: the refused certificate was not reported: $err"
        }
    }

    # One completion per token, the token gone before the caller's command
    # runs so it can start another transfer or cancel from inside it.
    method Finish {tok result} {
        if {![info exists Transfers($tok)]} return
        set t $Transfers($tok)
        catch {tacky::clock after cancel [dict get $t timer]}
        unset Transfers($tok)
        {*}[dict get $t command] $tok $result
    }
}
