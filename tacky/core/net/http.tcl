# http.tcl - the engine of the package `tacky::core::net` (net.tcl sources
# it): the HTTP client of the builtin transfer backend and of any Tcl
# program, in Tcl (HTTP-TCL.md §3; TRANSFER.md §8; the transfer object,
# tacky/xmpp/modules/transfer.tcl, drives the handle API). `tacky::core::net`
# holds the library's network protocols and has three children: `socket`
# (connect, cancel), `tls` (import, status, ...) and this engine, `http`.
# https is only http over a channel `tls` has wrapped: the engine dials
# with `socket::connect`, and for an https URL wraps the channel it gets
# back (the handle's `-tls`, `tls::import` by default) before speaking
# HTTP/1.1 over whatever channel it now holds; a server half may join the
# family one day. The user plans to move the rest of the engine itself
# into the Rust core later, with tacky::core::net::http::* staying as the
# Tcl API over it.
#
# Its commands are ::tacky::core::net::http::* and its handles https1,
# https2, ...; until 2026-10-07 it was `tackyhttp` (the file
# tackyhttp.tcl), then `tacky::http` (lib/http/client.tcl, commands
# ::tacky::http::*, handles http1, ...), then `tacky::https::request`
# (lib/https/request.tcl, commands ::tacky::https::request::*), then
# `tacky::https` (tacky/https, commands ::tacky::https::*), then
# `tacky::net` (tacky/net, this file then named client.tcl, commands
# ::tacky::net::https::*), then `tacky::core::net` with this file's
# commands still ::tacky::core::net::https::* -- all for part of that
# same day.
#
# The handle API:
#
#   tacky::core::net::http::open -command CMD ?-tls CMD?   -> handle
#   tacky::core::net::http::start HANDLE SPEC
#       SPEC a dict: id method url ?path type body headers timeout_ms
#       max_bytes ca_file tls_overrides?
#   tacky::core::net::http::cancel HANDLE ID
#   tacky::core::net::http::close HANDLE
#
# -tls is the wrap step for an https URL, `tacky::core::net::tls::import`
# by default: a command prefix called as `{*}CMD CHAN -servername HOST
# ?-cafile PATH? ?-pin SHA256? ?-ignore-until EPOCH?`, returning the
# channel to speak HTTP/1.1 over from here on (CHAN itself, usually, having
# stacked its TLS in place as tacky::core::net::tls::import does). Plain
# http wraps nothing and is accepted only from a loopback host, as before.
#
# The one-call verbs, over one process-wide handle opened on first use:
#
#   tacky::core::net::http::get URL ?-path FILE? ?OPTIONS? -command CB   -> ID
#   tacky::core::net::http::post URL (-body TEXT | -path FILE) ?-type MIME? ?OPTIONS?
#       -command CB                                            -> ID
#   tacky::core::net::http::put URL (-body TEXT | -path FILE) ?-type MIME? ?OPTIONS?
#       -command CB                                            -> ID
#   tacky::core::net::http::cancel ID
#
#   OPTIONS: -headers {NAME VALUE ..} -timeout-ms MS -max-bytes N
#            -ca-file PEM -tls-overrides LIST -progress CB
#
# A verb is the spec of `start` built from its options, under an id of its
# own (https-1, https-2, ...). CB is called once as `{*}CB DONE`, DONE the
# engine's done dict below (a download's with `path` added); -progress as
# `{*}CB {received R total T}`. `cancel ID` ends it with error `cancelled`,
# delivered like any other end; an unknown or finished ID is nothing. An
# error in a callback is the event loop's background error and the other
# callbacks still run. Unknown options, a missing -command and a verb with
# neither or both of -body and -path are argument errors in the engine's
# words; anything the spec gets wrong is `start`'s refusal.
#
# Events reach CMD as `{*}CMD HANDLE EVENTS`, EVENTS a list of dicts, oldest
# first: {type progress id received total} (throttled to a few a second;
# total 0 while unknown) and {type done id status error body url}, exactly
# once per started transfer -- `status` the HTTP code of a completed exchange
# (any code, the caller judges it) with `error` empty, or `status` 0 and
# `error` one of `cancelled`, `timeout`, `too large` or the reason; `body`
# the response text of a memory GET/POST; `url` the URL that answered (the
# spec's or the last redirect's), empty on an error. A done whose error is a
# certificate the verifier refused also carries `certificate`, the refused
# leaf's report (tacky::core::net::tls::status's: host reason sha256 subject issuer
# not_before not_after detail).
#
# `tls_overrides` (CERTPIN) is the list of dicts {host ?sha256? ?ignore_until?}
# an account keeps for the certificates its user accepted although they do
# not verify (account.tcl): the entry whose host is the one being dialled --
# the origin's, or a redirect's -- is handed to the handle's -tls command as
# -pin and -ignore-until. Nothing is excused for any other host. Delivered from the
# event loop (`after 0`), never from inside a command; nothing is delivered
# for a handle once it is closed.
#
# Plain http goes only to this machine (127.0.0.0/8, ::1, localhost): a
# start with an http URL for any other host, and a redirect to one, end in a
# done whose error is "plain http only to this machine: URL", the words the
# client module http.tcl uses for the same refusal (since 2026-10-07; a
# redirect from https to http is refused as before).
#
# Until 2026-09-29 this was ext/tackyhttp, a C binding over tacky-core's
# Rust client (src/http.rs, one thread per transfer; both gone, HTTP-TCL.md
# §4). The rules are that
# client's, all of them, now as one event-driven state machine per transfer
# on the interpreter's own loop: one request, one connection,
# `Connection: close`, no keep-alive, no compression, no proxies, HTTP/1.1
# only. Dialed over `tacky::core::net::socket::connect` (the stream core's resolve,
# happy eyeballs and deadline, since 2026-10-07; plain `socket -async` and
# its own writable wait before it) rather than the core `http` package,
# which always sends Accept and Accept-Encoding, takes its User-Agent and
# compression from process-wide `http::config`, gives a body without a type
# the form type, and neither bounds a response head nor tells a truncated
# body from a whole one (HTTP-TCL.md §5).
#
# The socket itself is tacky-core's (resolve, the RFC 8305 staggered
# attempts, the connect deadline -- transport::dial behind
# tacky::core::net::socket::connect); the default wrap for an https URL is
# rustls through tacky::core (tacky::core::net::tls::import, with the
# spec's ca_file trusted beside the platform's roots): the same trust as
# the XMPP connection. Both are required at the first https request only,
# so a build without them (the browser worker, no sockets at all) loads
# this package regardless and fails every dial the way a build whose core
# lacks `tacky::core::net::socket::connect` does: cleanly, as a done
# error, never a hang.
#
# Errors raise with -errorcode {TACKY tacky::core::net::http <code> <NAME>}: ARG (1)
# for a refused spec or option, BAD_HANDLE (-1) for an unknown handle; a spec
# that is not a dict, a count that is not an integer or headers that are not
# a dict are plain Tcl errors, as the C binding had them. Until 2026-10-07 the
# errorcode was {ATCL http <code> <NAME>}, then {TACKY tacky::https <code>
# <NAME>}, then {TACKY tacky::net::https <code> <NAME>}, then {TACKY
# tacky::core::net::https <code> <NAME>} -- all for part of that same day.

package require Tcl 9.0

namespace eval ::tacky::core::net::http {
    # A memory sink holds at most this, whatever max_bytes says: a broker's
    # answer is a few hundred bytes, and nothing that goes to memory should
    # be an attachment.
    variable MEMORY_BOUND [expr {1 << 20}]
    # Redirects followed before giving up; https -> http is never followed,
    # nor plain http to another machine (Allowed).
    variable MAX_REDIRECTS 10
    # The response head (status line and headers) may not exceed this.
    variable HEAD_BOUND [expr {64 << 10}]
    # A chunk-size or chunk-end line may not exceed this.
    variable LINE_BOUND 1024
    # Bytes read from a body file per write; also the socket's buffer.
    variable CHUNK [expr {64 << 10}]
    # Progress at most this often (ms), and always at the end.
    variable PROGRESS_MS 200

    variable handleSeq 0
    variable transferSeq 0
    # Per handle: the command, the queued events, the pending delivery
    # (an `after` id or ""), the transfers running (id -> state array), and
    # the wrap step an https dial stacks on the socket (-tls).
    variable Hcmd
    variable Hqueue
    variable Hwake
    variable Hactive
    variable Htls
    array set Hcmd {}
    array set Hqueue {}
    array set Hwake {}
    array set Hactive {}
    array set Htls {}
}

# ---------------------------------------------------------------------------
# The commands

proc ::tacky::core::net::http::open {args} {
    variable handleSeq
    variable Hcmd
    variable Hqueue
    variable Hwake
    variable Hactive
    variable Htls
    set command ""
    set have 0
    set tls ::tacky::core::net::tls::import
    set i 0
    for {} {$i + 1 < [llength $args]} {incr i 2} {
        switch -- [lindex $args $i] {
            -command { set command [lindex $args $i+1]; set have 1 }
            -tls     { set tls [lindex $args $i+1] }
            default  { Raise 1 ARG "unknown option; expected -command or -tls" }
        }
    }
    if {$i != [llength $args] || !$have} {
        return -code error -errorcode {TCL WRONGARGS} \
            {wrong # args: should be "tacky::core::net::http::open -command CMD ?-tls CMD?"}
    }
    set h https[incr handleSeq]
    set Hcmd($h) $command
    set Hqueue($h) {}
    set Hwake($h) ""
    set Hactive($h) {}
    set Htls($h) $tls
    return $h
}

proc ::tacky::core::net::http::start {handle spec} {
    variable transferSeq
    variable Hactive
    Handle $handle
    # Not a dict: the plain Tcl error, as Tcl_DictObjFirst gave it.
    dict size $spec
    set s [dict merge {id "" method "" url "" path "" type "" body ""
        headers {} timeout_ms 0 max_bytes 0 ca_file "" tls_overrides {} redirect_allowed ""} $spec]
    foreach k {timeout_ms max_bytes} {
        set v [dict get $s $k]
        if {![string is wideinteger -strict $v]} {
            if {[string is entier -strict $v]} {
                return -code error -errorcode {TCL VALUE NUMBER} \
                    "integer value too large to represent"
            }
            return -code error -errorcode {TCL VALUE NUMBER} "expected integer but got \"$v\""
        }
        if {$v < 0} { Raise 1 ARG "spec: $k must not be negative, got $v" }
    }
    # Headers that are not a dict: the plain Tcl error.
    dict size [dict get $s headers]
    set id [dict get $s id]
    if {$id eq "" || [dict get $s url] eq ""} { Raise 1 ARG "spec: id and url are required" }
    set method [dict get $s method]
    if {$method ni {GET PUT POST}} {
        Raise 1 ARG "spec: method must be GET, PUT or POST, not \"$method\""
    }
    set path [dict get $s path]
    set text [dict get $s body]
    # The file is the body of a PUT (and of a POST without text), the sink
    # of a GET; a POST's answer is always kept in memory.
    switch -- $method {
        GET  { set bodyKind none }
        PUT  {
            if {$path eq "" && $text ne ""} {
                set bodyKind bytes
            } elseif {$path ne "" && $text eq ""} {
                set bodyKind file
            } else {
                Raise 1 ARG "spec: a PUT needs a path or a body"
            }
        }
        POST { set bodyKind [expr {$path ne "" && $text eq "" ? "file" : "bytes"}] }
    }
    if {[dict exists $Hactive($handle) $id]} { Raise 1 ARG "$id is already running" }

    set t [namespace current]::t[incr transferSeq]
    upvar #0 $t T
    array set T [list handle $handle id $id method $method url [dict get $s url] \
        bodyKind $bodyKind path $path text $text type [dict get $s type] \
        headers [lsort -stride 2 -index 0 [dict merge {} [dict get $s headers]]] \
        sink [expr {$method eq "GET" && $path ne "" ? "file" : "memory"}] \
        maxBytes [dict get $s max_bytes] ca [dict get $s ca_file] \
        trust [dict get $s tls_overrides] certificate "" \
        sock "" src "" out "" lastProgress "" redirects 0 timer "" begin "" \
        dialToken "" timeoutMs [dict get $s timeout_ms] \
        redirectAllowed [dict get $s redirect_allowed]]
    dict set Hactive($handle) $id $t
    set ms [dict get $s timeout_ms]
    if {$ms > 0} {
        # `after` takes an int; a deadline past 24 days is none in practice.
        set T(timer) [after [expr {min($ms, 0x7fffffff)}] [list [namespace current]::Step $t Timeout]]
    }
    # The work begins on the event loop: nothing, not even a refusal of the
    # URL, is delivered from inside this call.
    set T(begin) [after 0 [list [namespace current]::Step $t Begin]]
    return
}

# cancel HANDLE ID (the handle API) or cancel ID (a verb's).
proc ::tacky::core::net::http::cancel {args} {
    switch -- [llength $args] {
        1 { return [CancelVerb [lindex $args 0]] }
        2 { return [CancelTransfer {*}$args] }
    }
    return -code error -errorcode {TCL WRONGARGS} \
        {wrong # args: should be "tacky::core::net::http::cancel ?HANDLE? ID"}
}

proc ::tacky::core::net::http::CancelTransfer {handle id} {
    variable Hactive
    Handle $handle
    if {[dict exists $Hactive($handle) $id]} {
        Fail [dict get $Hactive($handle) $id] cancelled
    }
    return
}

proc ::tacky::core::net::http::close {handle} {
    variable Hcmd
    variable Hqueue
    variable Hwake
    variable Hactive
    variable Htls
    if {![info exists Hcmd($handle)]} {
        Raise 1 BAD_HANDLE "no such http handle \"$handle\""
    }
    # Every transfer is cut and nothing more is delivered: the queued events
    # go with the handle.
    dict for {id t} $Hactive($handle) { Cleanup $t; unset $t }
    catch {after cancel $Hwake($handle)}
    unset Hcmd($handle) Hqueue($handle) Hwake($handle) Hactive($handle) Htls($handle)
    return
}

# ---------------------------------------------------------------------------
# The one-call verbs

namespace eval ::tacky::core::net::http {
    # The handle every verb runs on, opened at the first; the ids minted.
    variable verbHandle ""
    variable verbSeq 0
    # Per running verb id: {command CB progress CB path FILE}.
    variable Verbs
    array set Verbs {}
}

proc ::tacky::core::net::http::get {args} { Verb get GET $args }
proc ::tacky::core::net::http::post {args} { Verb post POST $args }
proc ::tacky::core::net::http::put {args} { Verb put PUT $args }

proc ::tacky::core::net::http::Verb {verb method argv} {
    variable verbHandle
    variable verbSeq
    variable Verbs
    set usage "wrong # args: should be \"tacky::core::net::http::$verb URL ?-option value ...? -command CB\""
    if {[llength $argv] < 1 || [llength $argv] % 2 == 0} {
        return -code error -level 2 -errorcode {TCL WRONGARGS} $usage
    }
    set url [lindex $argv 0]
    set known {-path -headers -timeout-ms -max-bytes -ca-file -tls-overrides -progress -command}
    if {$method ne "GET"} { lappend known -body -type }
    set o [dict create -path "" -headers {} -timeout-ms 0 -max-bytes 0 -ca-file "" \
        -tls-overrides {} -progress "" -command "" -body "" -type ""]
    set given {}
    foreach {k v} [lrange $argv 1 end] {
        if {$k ni $known} {
            Raise 1 ARG "unknown option \"$k\"; expected [join $known {, }]"
        }
        dict set o $k $v
        lappend given $k
    }
    if {"-command" ni $given} {
        return -code error -level 2 -errorcode {TCL WRONGARGS} $usage
    }
    if {$method ne "GET" && ("-body" in $given) == ("-path" in $given)} {
        Raise 1 ARG "spec: a $method needs a path or a body, not both"
    }
    if {$verbHandle eq ""} {
        set verbHandle [open -command [list [namespace current]::VerbEvents]]
    }
    set id https-[incr verbSeq]
    set spec [dict create id $id method $method url $url path [dict get $o -path] \
        type [dict get $o -type] body [dict get $o -body] headers [dict get $o -headers] \
        timeout_ms [dict get $o -timeout-ms] max_bytes [dict get $o -max-bytes] \
        ca_file [dict get $o -ca-file] tls_overrides [dict get $o -tls-overrides]]
    start $verbHandle $spec
    set Verbs($id) [dict create command [dict get $o -command] progress [dict get $o -progress] \
        path [expr {$method eq "GET" ? [dict get $o -path] : ""}]]
    return $id
}

proc ::tacky::core::net::http::CancelVerb {id} {
    variable verbHandle
    variable Verbs
    if {[info exists Verbs($id)]} { CancelTransfer $verbHandle $id }
    return
}

# The verbs' handle's events: each to its verb's callbacks, the done once.
proc ::tacky::core::net::http::VerbEvents {handle events} {
    variable Verbs
    foreach ev $events {
        set id [dict get $ev id]
        if {![info exists Verbs($id)]} continue
        set v $Verbs($id)
        if {[dict get $ev type] eq "progress"} {
            set cb [dict get $v progress]
            if {$cb eq ""} continue
            set call [list {*}$cb [dict create received [dict get $ev received] total [dict get $ev total]]]
        } else {
            unset Verbs($id)
            set done $ev
            if {[dict get $v path] ne ""} { dict set done path [dict get $v path] }
            set call [list {*}[dict get $v command] $done]
        }
        if {[catch {uplevel #0 $call} msg opts]} {
            catch {{*}[interp bgerror {}] $msg $opts}
        }
    }
}

# ---------------------------------------------------------------------------
# Helpers of the command surface

proc ::tacky::core::net::http::Raise {code name msg} {
    return -code error -level 2 -errorcode [list TACKY tacky::core::net::http $code $name] $msg
}

proc ::tacky::core::net::http::Handle {handle} {
    variable Hcmd
    if {![info exists Hcmd($handle)]} {
        return -code error -level 2 -errorcode {TACKY tacky::core::net::http -1 BAD_HANDLE} \
            "no such http handle \"$handle\""
    }
}

# A failure of the transfer in progress: Step turns it into its done event.
proc ::tacky::core::net::http::Abort {reason} {
    return -code error -level 2 -errorcode {TACKYHTTP ABORT} $reason
}

# Every callback of a transfer (file events, timers) goes through here: a
# transfer that has ended is not touched, and any error -- a refusal the
# steps raise with Abort, or a bug of this file -- ends the transfer with a
# done error rather than a background error, so a done always comes.
proc ::tacky::core::net::http::Step {t step args} {
    if {![info exists ${t}(id)]} return
    if {[catch {$step $t {*}$args} msg]} {
        if {[info exists ${t}(id)]} { Fail $t $msg }
    }
}

# Queue an event for HANDLE and make sure a delivery is scheduled.
proc ::tacky::core::net::http::Emit {handle ev} {
    variable Hqueue
    variable Hwake
    if {![info exists Hqueue($handle)]} return
    lappend Hqueue($handle) $ev
    if {$Hwake($handle) eq ""} {
        set Hwake($handle) [after 0 [list [namespace current]::Deliver $handle]]
    }
}

# Everything queued, as one list, to the handle's command. An error in the
# command is the event loop's background error, as it was from the C side.
proc ::tacky::core::net::http::Deliver {handle} {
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

proc ::tacky::core::net::http::Progress {t done total} {
    variable PROGRESS_MS
    upvar #0 $t T
    set now [clock milliseconds]
    if {$T(lastProgress) eq "" || $now - $T(lastProgress) >= $PROGRESS_MS
            || ($total > 0 && $done >= $total)} {
        set T(lastProgress) $now
        Emit $T(handle) [dict create type progress id $T(id) received $done total $total]
    }
}

# Close whatever the transfer holds. The file sink, if any, may be partial:
# the caller removes it. A dial still out is cancelled too (a no-op once it
# has already delivered; the contract's `cancel TOKEN`): its own done, if
# the stream core still sends one, lands on a transfer this has already
# unset, and Step's existence check drops it silently.
proc ::tacky::core::net::http::Cleanup {t} {
    upvar #0 $t T
    foreach k {timer begin} {
        if {$T($k) ne ""} { catch {after cancel $T($k)}; set T($k) "" }
    }
    if {$T(dialToken) ne ""} {
        catch {::tacky::core::net::socket::cancel $T(dialToken)}
        set T(dialToken) ""
    }
    foreach k {sock src out} {
        if {$T($k) ne ""} { catch {chan close $T($k)}; set T($k) "" }
    }
}

proc ::tacky::core::net::http::Finish {t status error body url} {
    variable Hactive
    upvar #0 $t T
    Cleanup $t
    set h $T(handle)
    set id $T(id)
    set ev [dict create type done id $id status $status error $error body $body url $url]
    if {$T(certificate) ne "" && $error ne ""} { dict set ev certificate $T(certificate) }
    unset $t
    # The id is free before its done is heard, as the C side had it.
    if {[info exists Hactive($h)]} { dict unset Hactive($h) $id }
    Emit $h $ev
}

proc ::tacky::core::net::http::Fail {t reason} {
    Finish $t 0 $reason "" ""
}

proc ::tacky::core::net::http::Timeout {t} {
    upvar #0 $t T
    set T(timer) ""
    Fail $t timeout
}

# ---------------------------------------------------------------------------
# URLs: the parts this client needs, as http.rs's Url had them

# -> dict {https 0|1 host H port P target /path?query}
proc ::tacky::core::net::http::ParseUrl {s} {
    # A fragment is the client's own and never goes on the wire.
    set hash [string first # $s]
    if {$hash >= 0} { set s [string range $s 0 $hash-1] }
    # Nothing that could end the request line early or split it.
    if {[regexp {[\x00-\x20\x7f]} $s]} { Abort "bad url: $s" }
    set sep [string first :// $s]
    if {$sep < 0} { Abort "bad url: $s" }
    switch -- [string tolower [string range $s 0 $sep-1]] {
        http    { set https 0 }
        https   { set https 1 }
        default { Abort "unsupported scheme in $s" }
    }
    set rest [string range $s $sep+3 end]
    if {[regexp -indices {[/?]} $rest at]} {
        set i [lindex $at 0]
        set authority [string range $rest 0 $i-1]
        set target [string range $rest $i end]
        if {[string index $target 0] eq "?"} { set target /$target }
    } else {
        set authority $rest
        set target /
    }
    # Userinfo is dropped: the last @ ends it.
    set at [string last @ $authority]
    if {$at >= 0} { set authority [string range $authority $at+1 end] }
    set port ""
    set havePort 0
    if {[string index $authority 0] eq "\["} {
        set close [string first "\]" $authority]
        if {$close < 0} { Abort "bad url: $s" }
        set host [string range $authority 1 $close-1]
        set after [string range $authority $close+1 end]
        if {[string index $after 0] eq ":"} {
            set port [string range $after 1 end]
            set havePort 1
        }
    } else {
        set colon [string last : $authority]
        if {$colon >= 0} {
            set host [string range $authority 0 $colon-1]
            set port [string range $authority $colon+1 end]
            set havePort 1
        } else {
            set host $authority
        }
    }
    if {$host eq ""} { Abort "bad url: $s" }
    if {$havePort} {
        if {![regexp {^[0-9]{1,5}$} $port] || $port > 65535} { Abort "bad port in $s" }
        set port [scan $port %d]
    } else {
        set port [expr {$https ? 443 : 80}]
    }
    return [dict create https $https host $host port $port target $target]
}

# A Location against the URL that answered with it: RFC 3986 §5.2's
# reference resolution for the references HTTP has -- a scheme makes it
# absolute (a `://` inside a query does not), `//host/p` keeps only the
# scheme, a path is merged with the base's directory (never its query) and
# its dot segments removed; the fragment is the client's own.
proc ::tacky::core::net::http::Resolve {base location} {
    set hash [string first # $location]
    if {$hash >= 0} { set location [string range $location 0 $hash-1] }
    if {[regexp {^[A-Za-z][A-Za-z0-9+.-]*:} $location]} { return [ParseUrl $location] }
    if {[regexp {[\x00-\x20\x7f]} $location]} { Abort "bad url: $location" }
    if {[string range $location 0 1] eq "//"} {
        return [ParseUrl [expr {[dict get $base https] ? "https" : "http"}]:$location]
    }
    set target [dict get $base target]
    set q [string first ? $target]
    set path [expr {$q >= 0 ? [string range $target 0 $q-1] : $target}]
    if {$location eq ""} {
        set next $target
    } elseif {[string index $location 0] eq "/"} {
        set next $location
    } elseif {[string index $location 0] eq "?"} {
        set next $path$location
    } else {
        set next [string range $path 0 [string last / $path]]$location
    }
    set q [string first ? $next]
    if {$q >= 0} {
        set next [RemoveDots [string range $next 0 $q-1]][string range $next $q end]
    } else {
        set next [RemoveDots $next]
    }
    dict set base target $next
    return $base
}

# RFC 3986 §5.2.4 on an absolute path.
proc ::tacky::core::net::http::RemoveDots {path} {
    set segs [lrange [split $path /] 1 end]
    set last [expr {[llength $segs] - 1}]
    set out {}
    set i 0
    foreach seg $segs {
        switch -- $seg {
            .  { if {$i == $last} { lappend out "" } }
            .. {
                set out [lrange $out 0 end-1]
                if {$i == $last} { lappend out "" }
            }
            default { lappend out $seg }
        }
        incr i
    }
    return /[join $out /]
}

# Same scheme, host and port: where the caller's headers may go.
# Whether a parsed URL may be dialled: https anywhere, plain http only to
# this machine (127.0.0.0/8, ::1, localhost), so nothing leaves it in the
# clear. The client module http.tcl keeps the same rule and the same words
# (tacky_http_url_refusal) for what a host asks.
proc ::tacky::core::net::http::Allowed {u} {
    if {[dict get $u https]} { return 1 }
    set host [string tolower [dict get $u host]]
    expr {$host in {localhost ::1}
        || [regexp {^127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$} $host]}
}

proc ::tacky::core::net::http::SameOrigin {a b} {
    expr {[dict get $a https] == [dict get $b https]
        && [string equal -nocase [dict get $a host] [dict get $b host]]
        && [dict get $a port] == [dict get $b port]}
}

proc ::tacky::core::net::http::HostHeader {u} {
    set host [dict get $u host]
    if {[string first : $host] >= 0} { set host \[$host\] }
    set default [expr {[dict get $u https] ? 443 : 80}]
    expr {[dict get $u port] == $default ? $host : "$host:[dict get $u port]"}
}

proc ::tacky::core::net::http::Render {u} {
    return [expr {[dict get $u https] ? "https" : "http"}]://[HostHeader $u][dict get $u target]
}

# ---------------------------------------------------------------------------
# The exchange

# The caller's headers, before any reach the wire: a name is an RFC 9110
# token, a value has no control byte (nothing can end the line or the head
# early), and the names the client writes itself, or that would change how
# the request is framed or what the connection becomes (Transfer-Encoding
# beside our Content-Length, TE, Trailer, Upgrade, Expect), are not the
# caller's.
proc ::tacky::core::net::http::CheckHeaders {headers type} {
    foreach {k v} $headers {
        if {![regexp {^[A-Za-z0-9!#$%&'*+.^_`|~-]+$} $k]} { Abort "bad header name \"$k\"" }
        if {[string tolower $k] in {host content-length content-type connection
                transfer-encoding te trailer upgrade expect}} {
            Abort "header $k is the client's own"
        }
        if {[regexp {[\x00-\x1f\x7f]} $v]} { Abort "control byte in the value of header $k" }
    }
    if {[regexp {[\x00-\x1f\x7f]} $type]} { Abort "control byte in the content type" }
}

# A trust anchor is read before anything else, whatever the scheme, as the
# Rust side's trust_of did: a missing or empty one is the transfer's error.
# The certificates themselves are tacky::core::net::tls's to judge, at the handshake.
proc ::tacky::core::net::http::CheckCaFile {ca} {
    if {$ca eq ""} return
    if {[catch {
        set f [::open $ca r]
        try { set pem [read $f] } finally { chan close $f }
    } err]} {
        Abort "ca_file $ca: [PosixReason $err]"
    }
    foreach line [split $pem \n] {
        if {[string trim $line] eq "-----BEGIN CERTIFICATE-----"} return
    }
    Abort "ca_file $ca: pem: no CERTIFICATE block"
}

# The reason of the last POSIX error, lower-cased as the C library says it;
# the message itself otherwise.
proc ::tacky::core::net::http::PosixReason {msg} {
    if {[lindex $::errorCode 0] eq "POSIX"} { return [lindex $::errorCode 2] }
    return $msg
}

proc ::tacky::core::net::http::Begin {t} {
    upvar #0 $t T
    set T(begin) ""
    CheckCaFile $T(ca)
    CheckHeaders $T(headers) $T(type)
    set T(origin) [ParseUrl $T(url)]
    if {![Allowed $T(origin)]} { Abort "plain http only to this machine: $T(url)" }
    set T(cur) $T(origin)
    if {$T(bodyKind) eq "bytes"} {
        set T(bytes) [encoding convertto utf-8 $T(text)]
    }
    Exchange $t
}

# One exchange: a connection of its own, the request, the response head.
proc ::tacky::core::net::http::Exchange {t} {
    variable CHUNK
    upvar #0 $t T
    foreach k {sock src} {
        if {$T($k) ne ""} { catch {chan close $T($k)}; set T($k) "" }
    }
    set T(buf) ""
    set T(interim) 0
    set T(phase) connect
    # The body, from its start: a 307/308 sends it again.
    switch -- $T(bodyKind) {
        file {
            if {[catch {::open $T(path) rb} f]} {
                Abort "cannot read $T(path): [PosixReason $f]"
            }
            set T(src) $f
            set T(size) [file size $T(path)]
        }
        bytes { set T(size) [string length $T(bytes)]; set T(offset) 0 }
        none  { set T(size) 0 }
    }
    set u $T(cur)
    if {[info commands ::tacky::core::net::socket::connect] eq ""} {
        # tacky::core at the first dial of any kind, not only https: a
        # build without it (the browser worker, no sockets there at all)
        # has the package without the command, and the require below just
        # fails, caught, leaving the dial to end the same way.
        catch {package require tacky::core}
    }
    if {[info commands ::tacky::core::net::socket::connect] eq ""} {
        Abort "cannot connect to [HostHeader $u]: no tacky::core::net in this build"
    }
    # `-timeout` bounds resolve+connect; the engine's own deadline (Timeout
    # above, covering the whole transfer, redirects included) is the same
    # ms, so the two never disagree about when a dial has taken too long.
    # No deadline at all (timeout_ms 0) is as near to one as `after` allows.
    set dialMs [expr {$T(timeoutMs) > 0 ? min($T(timeoutMs), 0x7fffffff) : 0x7fffffff}]
    if {[catch {
        ::tacky::core::net::socket::connect [dict get $u host] [dict get $u port] \
            -timeout $dialMs -command [list [namespace current]::Step $t Dialed]
    } token]} {
        Abort "cannot connect to [HostHeader $u]: $token"
    }
    set T(dialToken) $token
}

# The dial's one event (the contract's CB), delivered from the event loop:
# on success, CHAN is configured exactly as `socket -async`'s was and the
# exchange continues where it always did (TLS for https, the request head
# for plain http); on failure the words are the engine's own for a failed
# dial -- `timeout` bare (Timeout above says the same word for the same
# deadline), `cancelled` bare (the engine's own cancel normally ends the
# transfer first, through CancelTransfer; this is only reached if the
# stream core's own cancelled event somehow wins the race), and
# `cannot connect to HOST:PORT: TEXT` for resolve, refused or io, the
# wording `fconfigure -error` used to read off a failed `socket -async`.
proc ::tacky::core::net::http::Dialed {t token result} {
    variable CHUNK
    upvar #0 $t T
    set T(dialToken) ""
    if {[dict get $result ok]} {
        set s [dict get $result channel]
        set T(sock) $s
        fconfigure $s -blocking 0 -translation binary -buffering full -buffersize $CHUNK
        if {![dict get $T(cur) https]} {
            SendHead $t
        } else {
            StartTls $t
        }
        return
    }
    switch -- [dict get $result kind] {
        timeout   { Abort timeout }
        cancelled { Abort cancelled }
        default   { Abort "cannot connect to [HostHeader $T(cur)]: [dict get $result error]" }
    }
}

# TLS over the channel tacky::core::net::socket::connect handed back, exactly as
# over `socket -async`'s before it.
proc ::tacky::core::net::http::StartTls {t} {
    variable Htls
    upvar #0 $t T
    set s $T(sock)
    # tacky::core's TLS (the default -tls plug) at the first https request
    # only, whether used directly or only loaded as a side effect of the
    # dial above; a build whose core has no TLS object (the browser's) has
    # the package without the command, so the wrap below simply fails,
    # worded as any other https refusal, and a caller's own -tls fails the
    # same way if it does.
    catch {package require tacky::core}
    set host [dict get $T(cur) host]
    set opts [list -servername $host]
    if {$T(ca) ne ""} { lappend opts -cafile $T(ca) }
    lappend opts {*}[TrustOptions $T(trust) $host]
    if {[catch {uplevel #0 [list {*}$Htls($T(handle)) $s {*}$opts]} wrapped]} {
        Abort "https: $wrapped"
    }
    set T(sock) $wrapped
    Handshake $t
}

# Driven by readability: the ClientHello goes out from the first call, and
# every flight after it answers one that arrived. A verification failure
# raises with the reason, which is the transfer's error.
proc ::tacky::core::net::http::Handshake {t} {
    upvar #0 $t T
    set s $T(sock)
    fileevent $s readable {}
    if {[catch {tacky::core::net::tls::handshake $s} done]} {
        # A refused certificate's report rides on the done (CERTPIN).
        catch {set T(certificate) [dict get [tacky::core::net::tls::status $s] certificate]}
        Abort $done
    }
    if {$done} {
        SendHead $t
    } else {
        fileevent $s readable [list [namespace current]::Step $t Handshake]
    }
}

# The -pin/-ignore-until of the tls_overrides entry for `host`, if any.
proc ::tacky::core::net::http::TrustOptions {overrides host} {
    set host [string tolower $host]
    foreach o $overrides {
        if {![dict exists $o host] || [string tolower [dict get $o host]] ne $host} continue
        set opts {}
        if {[dict exists $o sha256] && [dict get $o sha256] ne ""} {
            lappend opts -pin [dict get $o sha256]
        }
        if {[dict exists $o ignore_until] && [dict get $o ignore_until] ne ""} {
            lappend opts -ignore-until [dict get $o ignore_until]
        }
        return $opts
    }
    return {}
}

proc ::tacky::core::net::http::SendHead {t} {
    upvar #0 $t T
    set u $T(cur)
    # The caller's headers go to the origin it named and nowhere else: a
    # slot's bearer re-sent to whatever host a redirect names is the bearer
    # handed to that host.
    set head "$T(method) [dict get $u target] HTTP/1.1\r\nHost: [HostHeader $u]\r\nUser-Agent: tacky\r\nConnection: close\r\n"
    if {[SameOrigin $T(origin) $u]} {
        foreach {k v} $T(headers) { append head "$k: $v\r\n" }
    }
    if {$T(bodyKind) ne "none"} {
        append head "Content-Length: $T(size)\r\n"
        if {$T(type) ne ""} { append head "Content-Type: $T(type)\r\n" }
    }
    append head \r\n
    set s $T(sock)
    if {[catch {puts -nonewline $s [encoding convertto utf-8 $head]; flush $s} err]} {
        Abort "sending: $err"
    }
    if {$T(bodyKind) eq "none"} {
        StartRead $t
    } else {
        set T(sent) 0
        set T(phase) send
        fileevent $s writable [list [namespace current]::Step $t SendBody]
    }
}

# One chunk per writable socket whose buffer has drained, so a cancel or a
# deadline is seen between chunks and a file is never held in memory.
proc ::tacky::core::net::http::SendBody {t} {
    variable CHUNK
    upvar #0 $t T
    set s $T(sock)
    if {[chan pending output $s] > 0} {
        if {[catch {flush $s} err]} { Abort "sending: $err" }
        return
    }
    if {$T(bodyKind) eq "file"} {
        if {[catch {read $T(src) $CHUNK} data]} { Abort "reading the body: $data" }
    } else {
        set data [string range $T(bytes) $T(offset) [expr {$T(offset) + $CHUNK - 1}]]
        incr T(offset) [string length $data]
    }
    if {$data eq ""} {
        fileevent $s writable {}
        StartRead $t
        return
    }
    if {[catch {puts -nonewline $s $data; flush $s} err]} { Abort "sending: $err" }
    incr T(sent) [string length $data]
    Progress $t $T(sent) $T(size)
}

proc ::tacky::core::net::http::StartRead {t} {
    upvar #0 $t T
    set T(phase) head
    fileevent $T(sock) readable [list [namespace current]::Step $t Readable]
}

proc ::tacky::core::net::http::Readable {t} {
    upvar #0 $t T
    set s $T(sock)
    if {[catch {read $s} data]} { Abort "receiving: $data" }
    append T(buf) $data
    set eof [eof $s]
    if {$T(phase) eq "head"} {
        if {![Head $t $eof]} return
    }
    Body $t $eof
}

# The status line and headers, once all of them are in; 1 when the body is
# next, 0 while more is needed or when the exchange was a redirect.
proc ::tacky::core::net::http::Head {t eof} {
    variable HEAD_BOUND
    upvar #0 $t T
    set end [string first \r\n\r\n $T(buf)]
    if {$end < 0} {
        if {[string length $T(buf)] > $HEAD_BOUND} { Abort "response head too large" }
        if {$eof} { Abort "no response" }
        return 0
    }
    if {$end + 4 > $HEAD_BOUND + 1} { Abort "response head too large" }
    set text [encoding convertfrom -profile replace utf-8 [string range $T(buf) 0 $end-1]]
    set T(buf) [string range $T(buf) $end+4 end]
    set lines [SplitCrlf $text]
    set statusLine [lindex $lines 0]
    set sp [string first " " $statusLine]
    set version [expr {$sp >= 0 ? [string range $statusLine 0 $sp-1] : $statusLine}]
    if {![string match HTTP/1.* $version]} { Abort "not an HTTP response: \"$statusLine\"" }
    set code [lindex [split [string range $statusLine $sp+1 end] " "] 0]
    if {$sp < 0 || ![regexp {^[0-9]{1,5}$} $code] || $code > 65535} {
        Abort "bad status line: \"$statusLine\""
    }
    set T(status) [scan $code %d]
    # An interim response (100 Continue unasked, 103 Early Hints) is not the
    # answer: read past it to the final head. 101 would switch protocols,
    # which nothing here asked for.
    if {$T(status) >= 100 && $T(status) < 200} {
        if {$T(status) == 101} { Abort "unexpected 101 Switching Protocols" }
        if {[incr T(interim)] > 16} { Abort "too many interim responses" }
        return [Head $t $eof]
    }
    # Names lower-cased, repeats kept (the first one wins a lookup), a line
    # without a colon dropped.
    set T(rheaders) {}
    foreach line [lrange $lines 1 end] {
        set colon [string first : $line]
        if {$line eq "" || $colon < 0} continue
        lappend T(rheaders) [string tolower [string trim [string range $line 0 $colon-1]]] \
            [string trim [string range $line $colon+1 end]]
    }
    if {$T(status) in {301 302 303 307 308}} {
        set loc [Header $T(rheaders) location]
        if {$loc ne ""} {
            Redirect $t $loc
            return 0
        }
    }
    BodyStart $t
    return 1
}

proc ::tacky::core::net::http::SplitCrlf {text} {
    set out {}
    while {[set i [string first \r\n $text]] >= 0} {
        lappend out [string range $text 0 $i-1]
        set text [string range $text $i+2 end]
    }
    lappend out $text
    return $out
}

proc ::tacky::core::net::http::Header {headers name} {
    foreach {k v} $headers {
        if {$k eq $name} { return $v }
    }
    return ""
}

proc ::tacky::core::net::http::Redirect {t loc} {
    variable MAX_REDIRECTS
    upvar #0 $t T
    set next [Resolve $T(cur) $loc]
    # Never down from TLS: the bytes (an upload, a plain share) would go in
    # the clear to a host the answer chose.
    if {[dict get $T(cur) https] && ![dict get $next https]} {
        Abort "redirect from https to http refused: $loc"
    }
    # Nor from this machine's plain http to another's.
    if {![Allowed $next]} { Abort "plain http only to this machine: [Render $next]" }
    # The caller's rule about where a redirect may lead (an automatic fetch
    # stays within the account's domain), judged on the resolved URL before
    # anything is dialed: a refused hop is never connected to. A rule that
    # throws refuses.
    if {$T(redirectAllowed) ne ""} {
        set to [Render $next]
        if {[catch {{*}$T(redirectAllowed) $to} ok] || ![string is true -strict $ok]} {
            Abort "redirect refused: $to"
        }
    }
    # 303, and 301/302 on a request with a body, become a GET of the new
    # place; 307/308 repeat the request as it was.
    if {$T(status) == 303 || ($T(status) in {301 302} && $T(method) ne "GET")} {
        set T(method) GET
        set T(bodyKind) none
    }
    # A body that still goes with it and carries an OAuth secret (a code
    # and its verifier, a refresh token, a client's secret: RFC 6749 §4.1.3,
    # §6) stays with its origin, as the caller's headers do: a token
    # endpoint's redirect does not hand them to another host.
    if {$T(bodyKind) eq "bytes" && ![SameOrigin $T(origin) $next]
            && [regexp {(?:^|&)(?:code|code_verifier|refresh_token|client_secret)=} $T(text)]} {
        Abort "redirect refused: [Render $next]"
    }
    if {[incr T(redirects)] > $MAX_REDIRECTS} {
        Abort "stopped after $MAX_REDIRECTS redirects"
    }
    set T(cur) $next
    Exchange $t
}

proc ::tacky::core::net::http::BodyStart {t} {
    variable MEMORY_BOUND
    upvar #0 $t T
    set T(phase) body
    set T(chunked) [string match *chunked* [string tolower [Header $T(rheaders) transfer-encoding]]]
    set T(length) ""
    if {!$T(chunked)} {
        set cl [string trim [Header $T(rheaders) content-length]]
        # A length that is not a number is none: the body runs to the close.
        if {[regexp {^[0-9]+$} $cl] && $cl < 2**64} { set T(length) [expr {$cl}] }
    }
    if {$T(sink) eq "memory"} {
        set T(bound) [expr {$T(maxBytes) == 0 ? $MEMORY_BOUND : min($T(maxBytes), $MEMORY_BOUND)}]
    } else {
        set T(bound) $T(maxBytes)
    }
    set T(total) [expr {$T(length) eq "" ? 0 : $T(length)}]
    set T(received) 0
    set T(collected) ""
    set T(cstate) size
    set T(left) [expr {$T(chunked) ? 0 : $T(total)}]
    BodyProgress $t 0 $T(total)
    # By Content-Length, before a byte of the body is read.
    if {$T(bound) > 0 && $T(total) > $T(bound)} { Abort "too large" }
    if {$T(sink) eq "file"} {
        if {[catch {::open $T(path) {WRONLY CREAT TRUNC BINARY}} f]} {
            Abort "cannot write $T(path): [PosixReason $f]"
        }
        set T(out) $f
    }
}

# A response body's progress is the download's; a PUT's or POST's answer is
# a few bytes nobody counts, and `0 of 0` after the upload's `n of n` would
# read as the transfer starting over.
proc ::tacky::core::net::http::BodyProgress {t done total} {
    upvar #0 $t T
    if {$T(method) eq "GET"} { Progress $t $done $total }
}

proc ::tacky::core::net::http::Deliver1 {t bytes} {
    upvar #0 $t T
    if {$bytes eq ""} return
    incr T(received) [string length $bytes]
    if {$T(bound) > 0 && $T(received) > $T(bound)} { Abort "too large" }
    if {$T(sink) eq "file"} {
        if {[catch {puts -nonewline $T(out) $bytes} err]} { Abort "cannot write $T(path): $err" }
    } else {
        append T(collected) $bytes
    }
    BodyProgress $t $T(received) $T(total)
}

proc ::tacky::core::net::http::Body {t eof} {
    upvar #0 $t T
    if {$T(chunked)} {
        Chunked $t $eof
    } elseif {$T(length) ne ""} {
        set take [expr {min($T(left), [string length $T(buf)])}]
        Deliver1 $t [string range $T(buf) 0 $take-1]
        set T(buf) [string range $T(buf) $take end]
        incr T(left) -$take
        if {$T(left) == 0} {
            Complete $t
        } elseif {$eof} {
            Abort "truncated body"
        }
    } else {
        # Until the peer closes: what `Connection: close` promises.
        Deliver1 $t $T(buf)
        set T(buf) ""
        if {$eof} { Complete $t }
    }
}

# A line of a chunked body (a size, the end of a chunk, the trailer), or
# "" with more set to 1 while it has not all arrived.
proc ::tacky::core::net::http::Line {t eof moreVar} {
    variable LINE_BOUND
    upvar #0 $t T
    upvar 1 $moreVar more
    set i [string first \r\n $T(buf)]
    if {$i < 0} {
        if {[string length $T(buf)] > $LINE_BOUND} { Abort "bad chunked body" }
        if {$eof} { Abort "truncated chunked body" }
        set more 1
        return ""
    }
    if {$i >= $LINE_BOUND} { Abort "bad chunked body" }
    set line [string range $T(buf) 0 $i-1]
    set T(buf) [string range $T(buf) $i+2 end]
    set more 0
    return [encoding convertfrom -profile replace utf-8 $line]
}

proc ::tacky::core::net::http::Chunked {t eof} {
    upvar #0 $t T
    while 1 {
        switch -- $T(cstate) {
            size {
                set line [Line $t $eof more]
                if {$more} return
                set hex [string trim [lindex [split $line \;] 0]]
                if {![regexp {^[0-9A-Fa-f]+$} $hex] || [string length [string trimleft $hex 0]] > 16} {
                    Abort "bad chunk size \"$hex\""
                }
                set n [expr "0x$hex"]
                if {$n == 0} {
                    set T(cstate) trailer
                } else {
                    set T(left) $n
                    set T(cstate) data
                }
            }
            data {
                if {$T(buf) eq ""} {
                    if {$eof} { Abort "truncated chunked body" }
                    return
                }
                set take [expr {min($T(left), [string length $T(buf)])}]
                Deliver1 $t [string range $T(buf) 0 $take-1]
                set T(buf) [string range $T(buf) $take end]
                incr T(left) -$take
                if {$T(left) == 0} { set T(cstate) crlf }
            }
            crlf {
                Line $t $eof more
                if {$more} return
                set T(cstate) size
            }
            trailer {
                # The trailer, up to the blank line.
                Line $t $eof more
                if {$more} return
                Complete $t
                return
            }
        }
    }
}

proc ::tacky::core::net::http::Complete {t} {
    upvar #0 $t T
    if {$T(out) ne ""} {
        set out $T(out)
        set T(out) ""
        if {[catch {chan close $out} err]} { Abort "cannot write: $err" }
    }
    BodyProgress $t $T(received) [expr {$T(total) == 0 ? $T(received) : $T(total)}]
    set body [expr {$T(sink) eq "memory"
        ? [encoding convertfrom -profile replace utf-8 $T(collected)] : ""}]
    Finish $t $T(status) "" $body [Render $T(cur)]
}

