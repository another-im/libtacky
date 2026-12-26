# spec.tcl - the transfer spec `start` takes (sourced by http.tcl): its
# keys, their defaults, and what `start` refuses before anything runs. Pure
# procedures. What can only be judged once the transfer runs (the URL, the
# headers, the trust anchor, the body file) is not here: those end in a
# done error (request.tcl, transfer.tcl), never in a raise.
#
# The keys of SPEC, every one but id, method and url optional:
#
#   id               the caller's name for the transfer, unique among the
#                    handle's running ones
#   method           GET, PUT or POST
#   url              http:// (to this machine only) or https://
#   path             a GET's sink file (the body is written there, never
#                    held in memory); a PUT's or POST's body file
#   body             a PUT's or POST's body as text, sent as UTF-8
#   type             the Content-Type of a body
#   secret_body      1: the body is a secret (a sign-in code, a token):
#                    repeated within the origin only (redirect.tcl) and not
#                    sent over a certificate only an exception let through
#                    (connect.tcl). 0 (the default): only when it is a text
#                    that carries one of OAuth's secrets, in a form or in
#                    JSON; a file body is not read for one, so a caller that
#                    has its text asks carries_secret (http.tcl)
#   headers          {NAME VALUE ...} for the origin only (request.tcl)
#   timeout_ms       one deadline for the whole transfer, redirects
#                    included; 0 is none
#   max_bytes        the most a response body may be (`too large`); 0 is
#                    none, and a memory answer is bounded anyway
#                    (MEMORY_BOUND)
#   ca_file          a PEM bundle trusted beside the platform's roots
#   tls_overrides    {{host H ?sha256 S? ?ignore_until EPOCH?
#                    ?ignore_sha256 S?} ...}: the certificates a user
#                    accepted although they do not verify, the entry of the
#                    host being dialled handed to the TLS plug as -pin,
#                    -ignore-until and -ignore-sha256 (connect.tcl)
#   redirect_allowed a command prefix asked `{*}CMD URL` before each
#                    redirect is followed; false, or an error, refuses it;
#                    `public` follows it and makes the transfer public-only
#                    (below) from that hop on (redirect.tcl)
#   proxy            "" or {host H port N ?username U? ?password W?}: a
#                    SOCKS5 proxy every dial of the transfer goes through,
#                    redirects' included, the host named to it and never
#                    looked up here (tacky::core::net::socket::connect's
#                    -proxy); nothing is dialled around it
#   public           1: a fetch nobody asked for (an automatic sticker
#                    download), made to the public internet only: https,
#                    no proxy, and every dial, each redirect's too, refuses
#                    an address of this device or of a private, shared,
#                    link-local, unique-local, multicast or reserved range
#                    (tacky::core::net::socket::connect's -public); such a
#                    host fails as "cannot connect to HOST:PORT: ... has no
#                    public address". 0 (the default): any address
#   offset           a GET's resume: the first OFFSET bytes of the body are
#                    already at `path` (a GET with a path only). The
#                    request asks `Range: bytes=OFFSET-`, with `if_range`
#                    as If-Range: a 206 whose Content-Range starts at
#                    OFFSET is appended there (the file cut to OFFSET
#                    first), a 200 is the whole body written from the start,
#                    any other answer (a 416 among them) goes to memory and
#                    leaves the file as it was; a 206 starting elsewhere is
#                    the error "bad Content-Range: ...". 0 (the default):
#                    no Range (receive.tcl)
#   if_range         the validator sent as If-Range with `offset`: a strong
#                    ETag or a Last-Modified date the first answer gave
#                    (the done's `validator`); "" sends none
#
# Other keys are ignored. The body: a GET has none; a PUT sends `path` or
# `body`, exactly one of them; a POST sends `path` when it has no `body`,
# else `body` (possibly empty). The answer goes to `path` for a GET that
# names one, to memory otherwise.

namespace eval ::tacky::http {
    variable SPEC_DEFAULTS {
        id "" method "" url "" path "" type "" body "" headers {}
        timeout_ms 0 max_bytes 0 ca_file "" tls_overrides {} redirect_allowed ""
        proxy "" public 0 secret_body 0 offset 0 if_range ""
    }
}

# SPEC with every key, plus body_kind (none, bytes or file) and sink
# (memory or file); raises as `start` documents.
proc ::tacky::http::CheckSpec {spec} {
    variable SPEC_DEFAULTS
    # Not a dict: the plain Tcl error.
    dict size $spec
    set s [dict merge $SPEC_DEFAULTS $spec]
    foreach key {timeout_ms max_bytes offset} { CheckCount $key [dict get $s $key] }
    foreach key {public secret_body} {
        if {![string is boolean -strict [dict get $s $key]]} {
            Raise 1 ARG "spec: $key must be a boolean"
        }
    }
    # Headers that are not a dict: the plain Tcl error.
    dict size [dict get $s headers]
    if {[dict get $s id] eq "" || [dict get $s url] eq ""} {
        Raise 1 ARG "spec: id and url are required"
    }
    set method [dict get $s method]
    if {$method ni {GET PUT POST}} {
        Raise 1 ARG "spec: method must be GET, PUT or POST, not \"$method\""
    }
    set path [dict get $s path]
    dict set s body_kind [BodyKind $method $path [dict get $s body]]
    dict set s sink [expr {$method eq "GET" && $path ne "" ? "file" : "memory"}]
    if {[dict get $s offset] > 0 && [dict get $s sink] ne "file"} {
        Raise 1 ARG "spec: an offset needs a GET with a path"
    }
    return $s
}

# A count (timeout_ms, max_bytes): a 64-bit integer, not negative.
proc ::tacky::http::CheckCount {key value} {
    if {![string is wideinteger -strict $value]} {
        if {[string is entier -strict $value]} {
            return -code error -level 2 -errorcode {TCL VALUE NUMBER} \
                "integer value too large to represent"
        }
        return -code error -level 2 -errorcode {TCL VALUE NUMBER} \
            "expected integer but got \"$value\""
    }
    if {$value < 0} { Raise 1 ARG "spec: $key must not be negative, got $value" }
}

# What a METHOD sends, given its path and body text: none, bytes or file.
proc ::tacky::http::BodyKind {method path text} {
    switch -- $method {
        GET  { return none }
        POST { return [expr {$path ne "" && $text eq "" ? "file" : "bytes"}] }
    }
    if {$path eq "" && $text ne ""} { return bytes }
    if {$path ne "" && $text eq ""} { return file }
    Raise 1 ARG "spec: a PUT needs a path or a body"
}
