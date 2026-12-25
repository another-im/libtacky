# transfer.tcl - the state machine of one transfer (sourced by http.tcl):
# its state dict, its life from `start` to its one done event, the steps'
# common wrapper, and the events' queue and delivery. The steps themselves
# are in connect.tcl (dial, wrap, handshake), request.tcl (head, body),
# receive.tcl (head, body, sink) and redirect.tcl (the next exchange).
#
# The life of a transfer:
#
#   start ─> Begin (on the loop: the checks, the URL) ─> Exchange
#   Exchange ─> Dial ─> Dialed ─> [Wrap ─> Handshake...] ─> SendHead
#            ─> [SendText... | SendFileChunk/FileChunkSent...]
#            ─> StartRead ─> Readable... ─> ReadHead
#            ─> Redirect ─> Exchange   (a 3xx with a Location)
#            ─> BodyStart ─> [Readable/Consume... | CopyBody/BodyCopied...]
#            ─> Complete ─> Finish ─> one done event
#   any step's error, the deadline (Timeout), cancel ─> Fail ─> Finish
#
# Concurrency. A handle runs any number of transfers at once, each with its
# own socket, its own TLS channel and its own state, and nothing serialises
# them: every step above is a callback of the event loop (a `socket::connect`
# answer, a `fileevent`, an `fcopy -command`, an `after`), does a bounded
# piece of work and returns. A step moves at most CHUNK bytes (one read,
# one write, one fcopy of -size CHUNK at most), so a turn of the loop costs
# each busy transfer a CHUNK's worth of work and TLS records, whatever the
# number of transfers or their size, and nothing here blocks: the channels
# are non-blocking, the only blocking channels are the body and sink files,
# and nothing here calls `vwait`, `update` or `after MS` without a script.
# Two costs are not chunked: a text body is converted to UTF-8 once, at
# Begin (keep large bodies in files), and a memory answer, at most
# MEMORY_BOUND, is converted once, at Complete. A callback a caller gives
# (the handle's -command, a verb's -command and -progress, a redirect rule,
# the TLS plug) runs inside this loop: it must return promptly and must not
# `vwait` or `update`, or every transfer of every handle waits with it.
#
# The state of a transfer is the dict State(T), T its name (t1, t2, ...),
# read and written through Get, Put, Bump and Append. Its keys:
#
#   handle id        the handle and the caller's id
#   method url       the request's method (GET after a 303) and the spec's URL
#   path type text   the body or sink file, the body's type, a text body
#   headers          the caller's headers, sorted by name
#   body_kind        none, bytes or file (none after a 303)
#   sink             memory or file
#   max_bytes        the spec's bound (0 none)
#   ca_file overrides the trust anchor and the tls_overrides list
#   rule             the redirect rule (redirect_allowed), "" for none
#   timeout_ms       the deadline
#   timer begin      the `after` ids of the deadline and of Begin, or ""
#   origin cur       the parsed URLs: the spec's, and the exchange's
#   redirects        the hops followed so far
#   dial             the socket::connect token while a dial is out, or ""
#   sock             the exchange's channel (the socket, then the TLS one)
#   src out          the body file being sent, the sink file, or ""
#   phase            begin, connect, tls, send, head or body
#   bytes size sent  a text body as UTF-8, the body's size, the bytes sent
#   buf              bytes read and not yet parsed (the head's)
#   interim          interim answers read past in this exchange
#   status rheaders  the answer's status and headers (response.tcl's dict)
#   decoder          the body's decoder (response.tcl)
#   bound total      the body's bound (0 none) and its announced length (0
#                    when unknown)
#   received         the body bytes received
#   collected        a memory sink's bytes
#   last_progress    when progress was last emitted (ms), or ""
#   certificate      a refused certificate's report, or ""
#   offset if_range  the spec's resume: the bytes already at `path` and
#                    the If-Range validator (spec.tcl)
#   base             where the body is being written in the file: `offset`
#                    for a 206, 0 otherwise; progress and the bound count
#                    from it
#   kept             1 once a 200 or 206 to a file sink began writing it
#   validator        that answer's strong ETag, else its Last-Modified, ""
#   length           the whole body's length when known (a 206's or 416's
#                    Content-Range, a 200's Content-Length), else ""

namespace eval ::tacky::http {
    # Transfers by name: their state dicts. transferSeq names them.
    variable State
    array set State {}
    variable transferSeq 0
}

# ---------------------------------------------------------------------------
# The state dict

proc ::tacky::http::Get {t key} {
    variable State
    dict get $State($t) $key
}

# Set KEY of T's state to VALUE; returns VALUE.
proc ::tacky::http::Put {t key value} {
    variable State
    dict set State($t) $key $value
    return $value
}

# Add N to KEY of T's state; returns the sum.
proc ::tacky::http::Bump {t key {n 1}} {
    variable State
    dict incr State($t) $key $n
    dict get $State($t) $key
}

# Append BYTES to KEY of T's state, in place.
proc ::tacky::http::Append {t key bytes} {
    variable State
    dict append State($t) $key $bytes
    return
}

# How many transfers are moving a file's bytes now, a body going up or one
# coming down into a file: what the XMPP sessions ask (liveness.tcl Grace)
# so a probe sent while a large upload fills the link is not given the
# grace of an idle one. A phone's uplink queues the probe behind the
# upload's bytes for seconds, and a one-second grace dropped the stream,
# again and again for as long as the upload ran.
proc ::tacky::http::bulk {} {
    variable State
    set n 0
    foreach t [array names State] {
        set st $State($t)
        set phase [dict get $st phase]
        if {($phase eq "send" && [dict get $st body_kind] eq "file")
                || ($phase eq "body" && [dict get $st sink] eq "file")} {
            incr n
        }
    }
    return $n
}

# ---------------------------------------------------------------------------
# Life

# A transfer of HANDLE for the checked SPEC (spec.tcl): its state made, its
# deadline armed, Begin queued. -> its name.
proc ::tacky::http::NewTransfer {handle spec} {
    variable State
    variable transferSeq
    set t t[incr transferSeq]
    set State($t) [dict create handle $handle id [dict get $spec id] \
        method [dict get $spec method] url [dict get $spec url] \
        path [dict get $spec path] type [dict get $spec type] text [dict get $spec body] \
        headers [lsort -stride 2 -index 0 [dict merge {} [dict get $spec headers]]] \
        body_kind [dict get $spec body_kind] sink [dict get $spec sink] \
        max_bytes [dict get $spec max_bytes] ca_file [dict get $spec ca_file] \
        overrides [dict get $spec tls_overrides] rule [dict get $spec redirect_allowed] \
        proxy [dict get $spec proxy] public [string is true [dict get $spec public]] \
        secret_body [string is true [dict get $spec secret_body]] timeout_ms [dict get $spec timeout_ms] timer "" begin "" \
        origin "" cur "" redirects 0 dial "" sock "" src "" out "" phase begin \
        bytes "" size 0 sent 0 buf "" interim 0 status 0 rheaders {} decoder {} \
        bound 0 total 0 received 0 collected "" last_progress "" certificate "" \
        offset [dict get $spec offset] if_range [dict get $spec if_range] \
        base 0 kept 0 validator "" length ""]
    set ms [dict get $spec timeout_ms]
    if {$ms > 0} {
        # `after` takes an int: a deadline past 24 days is none in practice.
        Put $t timer [tacky::clock after [expr {min($ms, 0x7fffffff)}] [list [namespace current]::Step $t Timeout]]
    }
    # Nothing, not even a refusal of the URL, is delivered from inside start.
    Put $t begin [tacky::clock after 0 [list [namespace current]::Step $t Begin]]
    return $t
}

# Every callback of a transfer comes through here: a transfer that has
# ended is not touched, and any error -- a refusal a step raised with
# Abort, or a bug -- ends it with a done error rather than a background
# error, so a done always comes.
proc ::tacky::http::Step {t step args} {
    variable State
    if {![info exists State($t)]} return
    if {[catch {$step $t {*}$args} msg]} {
        if {[info exists State($t)]} { Fail $t $msg }
    }
}

# End the transfer in progress with REASON (from inside a step).
proc ::tacky::http::Abort {reason} {
    return -code error -level 2 -errorcode {TACKY tacky::http 0 ABORT} $reason
}

# The first step: what can only be judged now, then the first exchange.
proc ::tacky::http::Begin {t} {
    Put $t begin ""
    CheckCaFile [Get $t ca_file]
    CheckHeaders [Get $t headers] [Get $t type]
    if {[Get $t offset] > 0} {
        foreach {name value} [Get $t headers] {
            if {[string tolower $name] in {range if-range}} {
                Abort "header $name is the client's own on a resume"
            }
        }
        if {[regexp {[\x00-\x1f\x7f]} [Get $t if_range]]} { Abort "control byte in if_range" }
    }
    set origin [ParseUrl [Get $t url]]
    if {![Allowed $origin]} { Abort "plain http only to this machine: [Get $t url]" }
    Put $t origin $origin
    Put $t cur $origin
    if {[Get $t body_kind] eq "bytes"} {
        Put $t bytes [encoding convertto utf-8 [Get $t text]]
    }
    Exchange $t
}

# One exchange with `cur`: a connection of its own, the body from its
# start (a 307 or 308 sends it again), the dial.
proc ::tacky::http::Exchange {t} {
    CloseChannels $t
    Put $t buf ""
    Put $t interim 0
    switch -- [Get $t body_kind] {
        file {
            set path [Get $t path]
            if {[catch {::open $path rb} f]} { Abort "cannot read $path: [PosixReason $f]" }
            Put $t src $f
            Put $t size [file size $path]
        }
        bytes { Put $t size [string length [Get $t bytes]] }
        none  { Put $t size 0 }
    }
    Dial $t
}

# The deadline.
proc ::tacky::http::Timeout {t} {
    Put $t timer ""
    Fail $t timeout
}

proc ::tacky::http::Fail {t reason} {
    Finish $t 0 $reason "" ""
}

# The end: everything closed, the state gone, the id free, the done queued.
proc ::tacky::http::Finish {t status error body url} {
    variable Hactive
    set handle [Get $t handle]
    set id [Get $t id]
    set done [dict create type done id $id status $status error $error body $body url $url]
    # A 429 or 503 that says when to ask again (Retry-After), in seconds.
    if {$error eq "" && $status in {429 503}} {
        set ra [RetryAfter [Header [Get $t rheaders] retry-after]]
        if {$ra ne ""} { dict set done retry_after $ra }
    }
    if {$error ne "" && [Get $t certificate] ne ""} { dict set done certificate [Get $t certificate] }
    set done [dict merge $done [ResumeInfo $t]]
    Discard $t
    # The id is free before its done is heard.
    if {[info exists Hactive($handle)]} { dict unset Hactive($handle) $id }
    Emit $handle $done
}

# What a resume needs to know of T's file, for its done (any done) and its
# cancel: once a 200 or 206 began writing the file, `validator` (its
# strong ETag, else its Last-Modified, "" for neither) and `offset` (where
# this answer's bytes begin in the file: the spec's offset for a 206, 0
# for a 200); without them the file is as the caller left it (nothing
# written, or, without an offset, possibly an error page's bytes).
# `length`, the whole body's length, when an answer said it (a 416's
# Content-Range too).
proc ::tacky::http::ResumeInfo {t} {
    set out {}
    if {[Get $t kept]} {
        dict set out validator [Get $t validator]
        dict set out offset [Get $t base]
    }
    if {[Get $t length] ne ""} { dict set out length [Get $t length] }
    return $out
}

# Close whatever T holds and forget it, with no event.
proc ::tacky::http::Discard {t} {
    variable State
    foreach key {timer begin} {
        if {[Get $t $key] ne ""} { tacky::clock after cancel [Get $t $key] }
    }
    # A dial still out is cancelled (a no-op once it has answered); its
    # answer, should one still come, finds no state and is dropped by Step.
    if {[Get $t dial] ne ""} { catch {::tacky::core::net::socket::cancel [Get $t dial]} }
    CloseChannels $t
    if {[Get $t out] ne ""} { catch {chan close [Get $t out]} }
    unset State($t)
}

# The exchange's channels: the socket (with whatever TLS is stacked on it)
# and the body file. Closing them stops any fcopy on them.
proc ::tacky::http::CloseChannels {t} {
    foreach key {sock src} {
        if {[Get $t $key] ne ""} {
            catch {chan close [Get $t $key]}
            Put $t $key ""
        }
    }
}

# ---------------------------------------------------------------------------
# Events

# Progress of T, throttled to one per PROGRESS_MS, and always the last
# (RECEIVED reaching a known TOTAL).
proc ::tacky::http::Progress {t received total} {
    variable PROGRESS_MS
    set now [tacky::clock milliseconds]
    set last [Get $t last_progress]
    if {$last eq "" || $now - $last >= $PROGRESS_MS || ($total > 0 && $received >= $total)} {
        Put $t last_progress $now
        Emit [Get $t handle] [dict create type progress id [Get $t id] received $received total $total]
    }
}

# Queue EVENT for HANDLE and make sure a delivery is scheduled: the events
# of one turn reach the handle's command together, oldest first.
proc ::tacky::http::Emit {handle event} {
    variable Hqueue
    variable Hwake
    if {![info exists Hqueue($handle)]} return
    lappend Hqueue($handle) $event
    if {$Hwake($handle) eq ""} {
        set Hwake($handle) [tacky::clock after 0 [list [namespace current]::DeliverEvents $handle]]
    }
}

# Everything queued for HANDLE, as one list, to its command. An error there
# is the event loop's background error.
proc ::tacky::http::DeliverEvents {handle} {
    variable Hcmd
    variable Hqueue
    variable Hwake
    if {![info exists Hcmd($handle)]} return
    set Hwake($handle) ""
    set events $Hqueue($handle)
    set Hqueue($handle) {}
    if {![llength $events]} return
    uplevel #0 [list {*}$Hcmd($handle) $handle $events]
}
