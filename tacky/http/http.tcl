# http.tcl - the package `tacky::http`: HTTP/1.1 in Tcl, spoken over a
# socket `tacky::core::net::socket::connect` dials and, for an https URL,
# over the channel a TLS library wraps around it (the handle's `-tls`, by
# default `tacky::core::net::tls::import`, rustls). The client of the
# builtin transfer backend (tacky/xmpp/client/httptransfer.tcl) and of any Tcl
# program. This file is the package: its public commands, the handle API's
# four and the errors; the other files of tacky/http/ hold one concern each
# (README.md has the map). It is not a general HTTP client: one request per
# connection, `Connection: close`, no keep-alive, no compression, no
# proxies, no cookies, HTTP/1.1 only; GET, PUT and POST.
#
# The handle API:
#
#   tacky::http::open ?-command CMD? ?-tls CMD?          -> HANDLE
#       A handle: a command to hear its transfers' events and the TLS plug
#       its https dials use. -command is required (the usage error says
#       so); -tls defaults to tacky::core::net::tls::import. An unknown
#       option is ARG.
#   tacky::http::start HANDLE SPEC                       -> ""
#       Starts one transfer. SPEC is a dict: id method url ?path type body
#       headers timeout_ms max_bytes ca_file tls_overrides
#       redirect_allowed proxy public offset if_range? (spec.tcl documents
#       each key and every refusal).
#       Nothing is delivered from inside this call, not even the refusal of
#       a URL: the work begins on the event loop. A spec that is wrong in
#       shape is refused here, with ARG or a plain Tcl error; an id still
#       running on the handle is ARG.
#   tacky::http::cancel HANDLE ID                        -> INFO
#       Ends transfer ID at once with error `cancelled`, delivered as any
#       other done; an unknown or finished ID is nothing. INFO is what that
#       done carries of a download's file (`validator`, `offset`, `length`,
#       below), {} when it carries none: a caller that stops hearing the
#       transfer at its cancel still learns whether the file holds a
#       resumable start.
#   tacky::http::close HANDLE                            -> ""
#       Cuts every transfer of the handle and forgets it: nothing more is
#       delivered for it, queued events included.
#   tacky::http::bulk                                    -> N
#       How many transfers of every handle are moving a file's bytes now
#       (a file body going up, a body coming down into a file): what the
#       XMPP sessions ask before they judge a probe's silence.
#
#   tacky::http::carries_secret TEXT                     -> 0|1
#       Whether a body carries one of OAuth's secrets (code, code_verifier,
#       refresh_token, client_secret), as a form's field or a JSON object's
#       member at any depth: what makes a text body a secret by itself. For
#       a caller that sends the text as a file (`path`), which is not read:
#       it says the answer in the spec's `secret_body`.
#
# HANDLE is a name (https1, https2, ...), never reused. An unknown or closed
# handle is BAD_HANDLE for start, cancel and close.
#
# Events reach CMD as `{*}CMD HANDLE EVENTS`, from the event loop, EVENTS a
# list of dicts, oldest first:
#
#   {type progress id ID received N total N}
#       a few a second at most (PROGRESS_MS), and always at the end; total
#       is 0 while unknown. An upload's progress counts the request body,
#       a download's the response body.
#   {type done id ID status N error TEXT body TEXT url URL ?certificate C? ?retry_after S?
#    ?validator V offset N? ?length N?}
#       exactly once per started transfer, last. A completed exchange has
#       `status` its HTTP code (any code: the caller judges it) and `error`
#       empty; anything else has `status` 0 and `error` the reason
#       (`cancelled`, `timeout`, `too large`, or the words of the step that
#       failed). `body` is the answer of a memory transfer, as UTF-8 text;
#       `url` the URL that answered (the spec's, or the last redirect's),
#       empty on an error. `certificate` rides only on the done of a
#       transfer whose certificate the TLS refused: the refused leaf's
#       report as tacky::core::net::tls::status gives it (host reason sha256
#       subject issuer not_before not_after detail). `retry_after` rides
#       on a 429 or 503 whose Retry-After says when to ask again: whole
#       seconds from now (an HTTP-date counted down), a day at most.
#       A download to a file whose answer, a 200 or a 206, began writing
#       it carries `validator` (its strong ETag, else its Last-Modified, ""
#       for neither: what a resume sends as If-Range) and `offset` (where
#       that answer's bytes begin in the file: the spec's offset for a 206,
#       0 for a 200), on an error too: the file then holds OFFSET plus the
#       bytes received of the body, a resumable start when the validator is
#       not empty. Without them the file was not written by an answer.
#       `length` is the whole body's length when an answer said it (a
#       206's or a 416's Content-Range, a 200's Content-Length).
#
# An error in CMD is the event loop's background error; delivery goes on.
#
# The one-call verbs (verbs.tcl), over one process-wide handle opened on
# first use:
#
#   tacky::http::get URL ?-path FILE? ?OPTIONS? -command CB                -> ID
#   tacky::http::post URL (-body TEXT | -path FILE) ?-type MIME? ?OPTIONS? -command CB -> ID
#   tacky::http::put URL (-body TEXT | -path FILE) ?-type MIME? ?OPTIONS? -command CB  -> ID
#   tacky::http::cancel ID
#
#   OPTIONS: -headers {NAME VALUE ..} -timeout-ms MS -max-bytes N
#            -ca-file PEM -tls-overrides LIST -proxy P -secret-body 0|1
#            -progress CB
#
# CB is called once as `{*}CB DONE`, DONE the done dict above (a download to
# a file with `path` added); -progress as `{*}CB {received N total N}`. IDs
# are https-1, https-2, ...
#
# The TLS plug. For an https URL the dialled socket is handed to the
# handle's -tls command as `{*}CMD CHAN -servername HOST ?-cafile PEM? ?-pin
# SHA256? ?-ignore-until EPOCH? ?-ignore-sha256 SHA256?` (from the
# tls_overrides entry of the host being dialled), which answers the channel
# to speak HTTP/1.1 over from then on: CHAN itself, with TLS stacked in
# place, as tacky::core::net::tls::import does, or a new channel. A channel
# tacky::core::net::tls knows has its handshake driven here, so a refusal is
# reported with its reason and its certificate; any other plug's channel is
# taken as ready and does its handshake inside the first reads and writes.
# A plug that raises ends the transfer with "https: MESSAGE". Over a
# tacky::core::net::tls channel whose certificate passed only by the
# user's exception (`-ignore-sha256` until `-ignore-until`, the one leaf the user was shown, unverified; a pin does not count), a request that
# would send a credential (an Authorization, Proxy-Authorization or Cookie
# header, or a body that is a secret) ends with "the server's
# certificate is accepted only by an exception; no credential is sent over
# it" before any of it goes out, as the XMPP session keeps to channel-bound
# mechanisms on such a stream (connect.tcl).
#
# Plain http goes only to this machine (127.0.0.0/8, ::1, localhost): any
# other host, by the spec's URL or a redirect's, ends the transfer with
# "plain http only to this machine: URL", never dialled (url.tcl).
#
# Loading. `package require tacky::http` loads no C: the C extension
# `tacky::core` (the socket and the default TLS) is required at the first
# dial, so a build without sockets (the browser worker) loads the package
# and fails every transfer cleanly, as a done error, never a hang.
#
# Errors raise with -errorcode {TACKY tacky::http <code> <NAME>}: ARG (1) for
# a refused spec or option, BAD_HANDLE (-1) for an unknown handle. A spec
# that is not a dict, a count that is not an integer and headers that are
# not a dict are plain Tcl errors. Wrong argument counts are {TCL WRONGARGS}.
#
# Its behaviour is pinned by tests/client/test_https.tcl.

package require Tcl 9.0
package require tacky::core::clock
package provide tacky::http 0.2

namespace eval ::tacky::http {
    # The bounds every transfer works under. CHUNK is the most one step of
    # a transfer moves in one turn of the event loop: one read of the
    # socket, one write of a body, one fcopy (README.md, "Concurrency").
    variable CHUNK [expr {64 << 10}]
    # A memory answer holds at most this, whatever max_bytes says: what goes
    # to memory is a broker's or a server's few hundred bytes, never a file.
    variable MEMORY_BOUND [expr {1 << 20}]
    # The response head (status line and headers) may not exceed this.
    variable HEAD_BOUND [expr {64 << 10}]
    # A chunk-size or chunk-end line may not exceed this.
    variable LINE_BOUND 1024
    # Interim (1xx) responses read past before giving up.
    variable MAX_INTERIM 16
    # Redirects followed before giving up.
    variable MAX_REDIRECTS 10
    # Progress at most this often per transfer (ms), and always at the end.
    variable PROGRESS_MS 200
    # The exception rule (connect.tcl): the caller's headers that are
    # credentials, lower case, and the done error of a request carrying
    # one, or a secret body, over a certificate only an exception let
    # through.
    variable CREDENTIAL_HEADERS {authorization proxy-authorization cookie}
    variable EXCEPTION_ONLY "the server's certificate is accepted only by an exception; no credential is sent over it"

    # The handles, by name: the command (-command), the TLS plug (-tls),
    # the events queued for the next delivery, the pending delivery (an
    # `after` id or ""), and the transfers running (a dict id -> transfer
    # name, the key of State in transfer.tcl).
    variable handleSeq 0
    variable Hcmd
    variable Htls
    variable Hqueue
    variable Hwake
    variable Hactive
    array set Hcmd {}
    array set Htls {}
    array set Hqueue {}
    array set Hwake {}
    array set Hactive {}
}

namespace eval ::tacky::http {
    set dir [file dirname [info script]]
    foreach file {url spec request response redirect connect receive transfer verbs} {
        source [file join $dir $file.tcl]
    }
    unset dir file
}

# ---------------------------------------------------------------------------
# The handle API

proc ::tacky::http::open {args} {
    variable handleSeq
    variable Hcmd
    variable Htls
    variable Hqueue
    variable Hwake
    variable Hactive
    set usage {wrong # args: should be "tacky::http::open -command CMD ?-tls CMD?"}
    if {[llength $args] % 2} {
        return -code error -errorcode {TCL WRONGARGS} $usage
    }
    set command ""
    set haveCommand 0
    set tls ::tacky::core::net::tls::import
    foreach {option value} $args {
        switch -- $option {
            -command { set command $value; set haveCommand 1 }
            -tls     { set tls $value }
            default  { Raise 1 ARG "unknown option \"$option\"; expected -command or -tls" }
        }
    }
    if {!$haveCommand} {
        return -code error -errorcode {TCL WRONGARGS} $usage
    }
    set handle https[incr handleSeq]
    set Hcmd($handle) $command
    set Htls($handle) $tls
    set Hqueue($handle) {}
    set Hwake($handle) ""
    set Hactive($handle) {}
    return $handle
}

proc ::tacky::http::start {handle spec} {
    variable Hactive
    CheckHandle $handle
    set spec [CheckSpec $spec]
    set id [dict get $spec id]
    if {[dict exists $Hactive($handle) $id]} { Raise 1 ARG "$id is already running" }
    dict set Hactive($handle) $id [NewTransfer $handle $spec]
    return
}

# cancel HANDLE ID (the handle API) or cancel ID (a verb's, verbs.tcl).
proc ::tacky::http::cancel {args} {
    switch -- [llength $args] {
        1 { return [CancelVerb [lindex $args 0]] }
        2 { return [CancelTransfer {*}$args] }
    }
    return -code error -errorcode {TCL WRONGARGS} \
        {wrong # args: should be "tacky::http::cancel ?HANDLE? ID"}
}

proc ::tacky::http::CancelTransfer {handle id} {
    variable Hactive
    CheckHandle $handle
    set info {}
    if {[dict exists $Hactive($handle) $id]} {
        set t [dict get $Hactive($handle) $id]
        set info [ResumeInfo $t]
        Fail $t cancelled
    }
    return $info
}

proc ::tacky::http::close {handle} {
    variable Hcmd
    variable Htls
    variable Hqueue
    variable Hwake
    variable Hactive
    CheckHandle $handle
    dict for {id t} $Hactive($handle) { Discard $t }
    if {$Hwake($handle) ne ""} { tacky::clock after cancel $Hwake($handle) }
    unset Hcmd($handle) Htls($handle) Hqueue($handle) Hwake($handle) Hactive($handle)
    return
}

# ---------------------------------------------------------------------------
# Errors

# Raise the public error NAME (code CODE) from the caller of the caller.
proc ::tacky::http::Raise {code name msg} {
    return -code error -level 2 -errorcode [list TACKY tacky::http $code $name] $msg
}

# BAD_HANDLE unless HANDLE is open.
proc ::tacky::http::CheckHandle {handle} {
    variable Hcmd
    if {![info exists Hcmd($handle)]} {
        return -code error -level 2 -errorcode {TACKY tacky::http -1 BAD_HANDLE} \
            "no such http handle \"$handle\""
    }
}
