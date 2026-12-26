# tacky_http -- the HTTP a host asks Tacky to make.
#
# A host moves no bytes over HTTP of its own: an upload into a XEP-0363
# slot, the download of an attachment, the SSO broker's token exchange all
# go through this module and the transfer object under it, so they get
# tacky/http over tacky::core::net::socket::connect, wrapped for https
# in tacky::core::net::tls -- rustls, the platform's roots and the user's
# anchor (tls_ca_file) -- the
# certificate answers of the account they are made for (CERTPIN: its pins
# and 7-day exceptions; the installation's list when they are of no
# account) and the redirect rules
# below. The one host that cannot is the browser tab: its worker has no
# sockets (-transfer memory, or none), and the page keeps its own fetch
# there; under memory a text exchange (`request`) is still made, the page
# moving it as the transfer object's `file <Transfer>`.
#
#   tacky http request  -method GET|POST|PUT -url U ?-headers {name value ...}?
#       ?-body TEXT? ?-type MIME? ?-timeout_ms MS? ?-acc JID? ?-proxy SOCKS5?
#       ?-secret_body 0|1? ?-id ID? -command CB ?-onerror ECB?
#         -> {status N body TEXT url U}: any completed exchange, any status
#            (the caller judges it), the body as text, a mebibyte at most.
#   tacky http upload   -id ID -url U ?-method PUT|POST? (-path FILE | -data BYTES)
#       ?-headers {...}? ?-type MIME? ?-timeout_ms MS? ?-acc JID?
#       ?-secret_body 0|1? -command CB ?-onerror ECB?
#         -> {status N body TEXT url U}
#   tacky http download -id ID -url U ?-path FILE? ?-max_bytes N? ?-headers {...}?
#       ?-timeout_ms MS? ?-acc JID? ?-auto 0|1? ?-from JID? ?-occupant_id ID?
#       ?-sticker 0|1? ?-keep_partial 0|1? ?-resume 0|1?
#       -command CB ?-onerror ECB?
#         -> {status N size N url U path FILE data BYTES resumed N}
#   tacky http cancel   -id ID
#   http <Progress>     -id ID -loaded N -total N   (total 0 while unknown)
#
# Anything that did not complete -- no route, TLS, a timeout, a stall, the
# size cap ("too large"), a refused redirect ("redirect refused: URL"), a
# cancel ("cancelled") -- reaches -onerror with the reason, and a download
# leaves nothing behind at its path. `-data` (an upload's bytes) and a
# download without `-path` (its bytes in the answer's `data`) cross the
# wire as base64 and are bounded (DATA_BOUND); anything larger names a
# file. A download answered with a status outside 2xx keeps nothing either:
# the answer says the status, and `size` is 0.
#
# Resuming (since 1.3.0, for a host that offers a retry of a large file):
# `-keep_partial 1` (with -path) leaves what arrived at -path when the
# download ends in a stall, a timeout, a network error or a cancel, if the
# answer named a validator (a strong ETag, else a Last-Modified): the url
# is noted with the file, its size and that validator (Kept, KEPT_MAX of
# them, the oldest forgotten; the files are the host's). `-resume 1` (with
# -path) continues such a file of the same -url, moved to this -path when
# it is elsewhere and still the size noted: `Range: bytes=N-` with
# `If-Range` (tacky/http's offset). A 206 starting at N is appended and
# progress counts from N with the whole length; a 200 (the server ignores
# ranges, or If-Range saw the file changed) is the whole file from the
# start; a 416 whose Content-Range says the length is N is the file
# complete, any other 416, a 206 starting elsewhere and a file that is no
# longer what was noted start again from 0 (once). With no file noted for
# the url the download starts from 0. The answer's `resumed` is the bytes
# kept from before, 0 for a download from the start. A sticker's hash, as
# any check of the whole, is judged on the whole file. Every other failure
# (too large, a refused redirect, a hash mismatch, a status outside 2xx)
# leaves nothing, as without the option. The rules:
#
# - https, or http to this machine (127.0.0.0/8, ::1, localhost) only:
#   nothing a host asks for goes out in the clear, and redirects never go
#   down from https (tacky/http, url.tcl and redirect.tcl).
# - An exchange with the -acc of a disabled account is refused before
#   anything is looked up or dialled ("account disabled", errorcode {TACKY
#   ACCOUNT DISABLED}; since 1.5.0; httptransfer.tcl Admit).
# - `-acc` makes the exchange that account's: its certificate answers
#   apply, and a certificate its TLS refuses is `account
#   <CertificateUntrusted>` (source https). Without it the installation's
#   answers apply and a refusal is `setting <CertificateUntrusted>`.
# - A request of no account may name a proxy (-proxy, since 1.5.0, issue
#   #152: a host's own web sign-in before `account add`), in the form and
#   with the check of `account add`'s: every dial of it goes there, its
#   redirects' too, the host named to the proxy and nothing looked up here,
#   and a proxy that cannot get there fails the request. With -acc the
#   account's own route applies and -proxy is only checked, as `account
#   oauth_begin` has it for an account that exists. Where the page or the
#   host moves the request (-transfer memory or host) no proxy can be kept
#   to, so one is refused, as an account's is (httptransfer.tcl).
# - An upload follows a redirect only within its origin (the slot's bytes
#   and headers belong to the host that issued the slot); a download or a
#   request follows any, ten deep. `-auto 1` marks an automatic fetch: the
#   sender (-from) must be one `attachment_autofetch` admits (under
#   contacts, the default, a contact or ourselves, wherever the URL is; a
#   room's occupant (-from room/nick, -occupant_id the message's) as the
#   contact the room shows behind them, and a sender the user trusts for
#   auto-download as a contact, since 1.3.0-beta6 (autofetch.tcl AdmitsSender);
#   anyone admits any sender), and the URL and
#   every redirect must be the account's domain or below it unless
#   `attachment_autofetch_foreign` allows any host (the gate
#   autofetch.tcl applies to its own downloads), and a refused hop is never
#   dialed.
# - `-auto 1 -sticker 1` is an automatic sticker fetch (stickers get
#   an auto-download choice of their own): judged
#   by `attachment_autofetch_stickers` (contacts, the default since 1.2.2:
#   a sender who is a contact or ourselves, wherever the URL is; never;
#   anyone: any sender) in place of attachment_autofetch and
#   attachment_autofetch_foreign. It is
#   https only, at most STICKER_MAX bytes whatever -max_bytes says, made to
#   the public internet only (no proxy; no address of this device or of a
#   private, shared, link-local or unique-local network, a redirect's
#   neither: tacky/http's `public`), and a body that does not hash to what
#   the sender's share advertised (hashes.tcl HashVerdictFile) is refused as
#   "hash mismatch" with nothing kept.
# - An upload or a download with no -timeout_ms runs as long as bytes move:
#   STALL_MS with no progress ends it ("stalled").
# - A download answered 429 or 503 (a gateway's or a limiter's "busy") is
#   asked again after the answer's Retry-After (1 to RETRY_AFTER_MAX_S
#   seconds), or RETRY_BASE_MS doubling when it names none, RETRY_TRIES
#   times, as downloads.tcl's own are (since 1.2.14); the last
#   answer is the host's. A cancel while it waits
#   ends it "cancelled".
# - A Content-Type among an upload's or a request's -headers is its -type
#   (when -type is empty); the header itself is the client's to write.
# - Under a certificate only an exception of the account's let through (a
#   pin does not count), a request or upload that would send a credential
#   (an Authorization, Proxy-Authorization or Cookie header, or a
#   body that is a secret: -secret_body, or one with an OAuth secret, the
#   SSO broker's code exchange) fails with "the
#   server's certificate is accepted only by an exception; no credential is
#   sent over it" before any of it goes out: tacky/http's exception rule,
#   the session's own (session/sasl.tcl, R3). An upload's -data is looked at
#   whole, up to its bound, as the UTF-8 text a request's -body goes out as
#   (issue #165). The file of its -path never is, whatever its size: a host
#   that puts a secret up from a file says -secret_body 1.

tacky::type tacky_http {
    option -owner -default ""

    # Enough for a broker's answer, and far more than one should be.
    typevariable MAX_BODY 1048576
    typevariable DEFAULT_TIMEOUT_MS 30000
    # The most an upload's -data or a download's in-reply data may be: they
    # cross the wire as base64 inside one JSON frame.
    typevariable DATA_BOUND [expr {16 << 20}]
    # An upload or download with no deadline of its own: ended when nothing
    # moved for this long, and in any case after the backstop.
    typevariable STALL_MS 60000
    # The most an automatic sticker fetch takes (512 KiB).
    typevariable STICKER_MAX 524288
    typevariable BACKSTOP_MS [expr {6 * 3600 * 1000}]
    # A download answered 429 or 503: asked again so many times, after the
    # Retry-After or the base wait doubling.
    typevariable RETRY_TRIES 2
    typevariable RETRY_BASE_MS 3000
    typevariable RETRY_AFTER_MAX_S 60
    # The private names of requests the host gave no id.
    typevariable Anon 0
    # The partial files noted for a resume, at most.
    typevariable KEPT_MAX 32

    # id -> {kind token command onerror dest scratch timer stall ?stalled?
    #        judge req keep url resume restarted}: resume {} or {N V}, the
    #        bytes at dest and the validator this try continues from.
    variable Running -array {}
    # url -> {path P size N validator V}: a partial file -keep_partial left
    # (the header's "Resuming").
    variable Kept -array {}

    constructor {args} {
        $self configurelist $args
    }

    destructor {
        foreach id [array names Running] {
            set r $Running($id)
            catch {tacky::clock after cancel [dict get $r timer]}
            catch {$options(-owner) transfer forget [dict get $r token]}
            $self Discard $r 1
        }
    }

    # --- the methods --------------------------------------------------------

    # Plain methods with their own delivery (as account link_device is): the
    # answer comes from the transfer's callback, not from these bodies; a
    # synchronous error still reaches -onerror through tacky_call.
    method request {args} { $self Request {} $args }

    # A request of account.tcl's sign-in, which no frame can name: it takes
    # -route, the proxy route of an OAuth sign-in for an account not made
    # yet, and -signin 1, for an account that is disabled (httptransfer.tcl).
    # `request` knows neither, so a host cannot say them.
    method SignIn {args} { $self Request {-route "" -signin 0} $args }

    method Request {more argv} {
        array set o {-route "" -signin 0}
        array set o [$self Options request [concat {-method GET -url "" -headers {} -body ""
            -type "" -timeout_ms "" -acc "" -id "" -proxy "" -secret_body 0} $more] $argv]
        if {![string is boolean -strict $o(-secret_body)]} { error "http request: -secret_body must be a boolean" }
        if {$o(-timeout_ms) eq ""} { set o(-timeout_ms) $DEFAULT_TIMEOUT_MS }
        $self Check request o
        # Raises on what is no proxy: never a request sent around it.
        if {$o(-proxy) ne ""} { set o(-route) [::tacky::xmpp::proxy::parse $o(-proxy)] }
        $self TypeFromHeaders o
        $self Start request $o(-id) "" "" $o(-command) $o(-onerror) 0 \
            -method $o(-method) -url $o(-url) -headers $o(-headers) \
            -body $o(-body) -type $o(-type) -timeout $o(-timeout_ms) \
            -max-bytes $MAX_BODY -acc $o(-acc) -route $o(-route) \
            -secret-body $o(-secret_body) -signin $o(-signin)
        return
    }

    method upload {args} {
        array set o [$self Options upload {-method PUT -url "" -path "" -data ""
            -headers {} -type "" -timeout_ms 0 -acc "" -id "" -secret_body 0} $args]
        if {$o(-id) eq ""} { error "http upload: -id is required" }
        if {![string is boolean -strict $o(-secret_body)]} { error "http upload: -secret_body must be a boolean" }
        $self Check upload o
        $self TypeFromHeaders o
        if {$o(-method) ni {PUT POST}} { error "http upload: -method must be PUT or POST" }
        if {($o(-path) ne "") + [dict exists $args -data] != 1} {
            error "http upload: exactly one of -path and -data"
        }
        set scratch ""
        if {$o(-path) ne ""} {
            if {![file isfile $o(-path)] || ![file readable $o(-path)]} {
                error "http upload: -path is not a readable file: $o(-path)"
            }
            # A host's bridge that lost the bytes on the way hands over an
            # empty file; putting it up would share nothing for good.
            if {[file size $o(-path)] == 0} {
                error "http upload: -path is an empty file: $o(-path)"
            }
            set src $o(-path)
        } else {
            if {[string length $o(-data)] > $DATA_BOUND} {
                error "http upload: -data is over $DATA_BOUND bytes; name a -path"
            }
            # Judged here, where the bytes are still at hand: the transfer
            # gets a file, and does not read it.
            if {!$o(-secret_body)} {
                set o(-secret_body) [::tacky::http::carries_secret \
                    [encoding convertfrom -profile replace utf-8 $o(-data)]]
            }
            set scratch [$self Scratch $o(-data)]
            set src $scratch
        }
        # The slot is the origin's: its bytes and its headers go nowhere else.
        if {[catch {
            $self Start upload $o(-id) "" $scratch $o(-command) $o(-onerror) \
                [expr {$o(-timeout_ms) == 0}] \
                -method $o(-method) -url $o(-url) -file $src -headers $o(-headers) \
                -type $o(-type) -timeout [$self Deadline $o(-timeout_ms)] -acc $o(-acc) \
                -secret-body $o(-secret_body) \
                -redirect-allowed [list tacky_http_same_origin $o(-url)]
        } err opts]} {
            if {$scratch ne ""} { catch {file delete -- $scratch} }
            return -options $opts $err
        }
        return
    }

    method download {args} { $self Download 0 {*}$args }

    # A download of ciphertext the library opens itself (deltachat.tcl's mail
    # by url, whose key is in no url): a sealed transfer (httptransfer.tcl
    # -sealed), which the browser worker's host moves where it moves no other
    # file. Not a host's method, as uploads.tcl's UploadSealed is not.
    # Nobody asked for it and a gateway named the url: beyond the account's
    # own server it is public-only, a redirect's hop too, as an automatic
    # download is (not through a proxy, which dials none of our network, nor
    # where the host moves it).
    method DownloadSealed {args} { $self Download 1 {*}$args }

    method Download {sealed args} {
        array set o [$self Options download {-url "" -path "" -max_bytes 0 -headers {}
            -timeout_ms 0 -acc "" -auto 0 -from "" -occupant_id "" -sticker 0 -id ""
            -keep_partial 0 -resume 0} $args]
        if {$o(-id) eq ""} { error "http download: -id is required" }
        $self Check download o
        if {![string is integer -strict $o(-max_bytes)] || $o(-max_bytes) < 0} {
            error "http download: -max_bytes must be a non-negative integer"
        }
        if {![string is boolean -strict $o(-auto)]} {
            error "http download: -auto must be a boolean"
        }
        if {![string is boolean -strict $o(-sticker)]} {
            error "http download: -sticker must be a boolean"
        }
        if {$o(-sticker) && !$o(-auto)} { error "http download: -sticker needs -auto" }
        foreach k {-keep_partial -resume} {
            if {![string is boolean -strict $o($k)]} { error "http download: $k must be a boolean" }
            if {$o($k) && $o(-path) eq ""} { error "http download: $k needs -path" }
        }
        set rule {}
        set max $o(-max_bytes)
        if {$o(-auto) && $o(-sticker)} {
            if {$o(-acc) eq ""} { error "http download: -auto needs -acc" }
            set why [$self StickerRefusal $o(-acc) $o(-url) $o(-from) $o(-occupant_id)]
            if {$why ne ""} { error "autofetch refused: $why" }
            set rule [list -public 1]
            set max [expr {$max == 0 ? $STICKER_MAX : min($max, $STICKER_MAX)}]
        } elseif {$o(-auto)} {
            if {$o(-acc) eq ""} { error "http download: -auto needs -acc" }
            set why [$self AutofetchRefusal $o(-acc) $o(-url) $o(-from) $o(-occupant_id)]
            if {$why ne ""} { error "autofetch refused: $why" }
            set rule [list -redirect-allowed [mymethod AutofetchHop $o(-acc)]]
            # Beyond the account's own server, public-only (downloads.tcl
            # StartFetch has the rule): an avatar by url and a host's -auto
            # download alike. A redirect beyond it makes the rest public-only too
            # (AutofetchHop).
            if {![host_within [attachment_url_host $o(-url)] [jid domain $o(-acc)]]} {
                lappend rule -public 1
            }
        }
        if {$sealed && $o(-acc) ne ""
                && [$options(-owner) transfer cget -backend] eq "builtin"
                && [$options(-owner) transfer ProxyRoute $o(-acc)] eq ""} {
            set rule [list -redirect-allowed [mymethod SealedHop $o(-acc)] \
                -public [expr {[$self SealedHop $o(-acc) $o(-url)] ne "1"}]]
        }
        set scratch ""
        if {$o(-path) ne ""} {
            set dest $o(-path)
        } else {
            set max [expr {$max == 0 ? $DATA_BOUND : min($max, $DATA_BOUND)}]
            set scratch [$self Scratch ""]
            set dest $scratch
        }
        set judge {}
        if {$o(-sticker)} { set judge [list $o(-acc) $o(-url) $o(-from)] }
        # A file noted for this url is continued (-resume) or forgotten: a
        # download from the start may write over it.
        set resume {}
        if {[string is true $o(-resume)]} {
            set resume [$self Resumable $o(-url) $dest]
        } else {
            unset -nocomplain Kept($o(-url))
        }
        if {[catch {
            $self Start download $o(-id) $dest $scratch $o(-command) $o(-onerror) \
                [expr {$o(-timeout_ms) == 0}] -judge $judge -resume $resume \
                -keep [string is true $o(-keep_partial)] \
                -method GET -url $o(-url) -file $dest -headers $o(-headers) \
                -timeout [$self Deadline $o(-timeout_ms)] -max-bytes $max \
                -acc $o(-acc) -sealed $sealed {*}$rule
        } err opts]} {
            if {$scratch ne ""} { catch {file delete -- $scratch} }
            return -options $opts $err
        }
        return
    }

    # Ends a running exchange with "cancelled"; an id that is not running
    # (finished, never started) is nothing to do.
    method cancel {args} {
        array set o {-id ""}
        array set o $args
        if {![info exists Running($o(-id))]} return
        set r $Running($o(-id))
        if {[dict get $r token] eq ""} {
            # Waiting to be asked again (RetryLater): nothing is on the wire.
            unset Running($o(-id))
            catch {tacky::clock after cancel [dict get $r timer]}
            $self Fail $r cancelled {}
            return
        }
        $options(-owner) transfer cancel [dict get $r token]
        return
    }

    # --- the machinery ------------------------------------------------------

    method Options {verb defaults argv} {
        array set o [concat $defaults {-command "" -onerror ""}]
        foreach {k v} $argv {
            if {![info exists o($k)]} { error "http $verb: unknown option $k" }
            set o($k) $v
        }
        if {$o(-url) eq ""} { error "http $verb: -url is required" }
        if {$o(-command) eq ""} { error "http $verb: -command is required" }
        return [array get o]
    }

    # What every verb checks before it touches the transfer object.
    method Check {verb var} {
        upvar 1 $var o
        if {![string is integer -strict $o(-timeout_ms)] || $o(-timeout_ms) < 0} {
            error "http $verb: -timeout_ms must be a non-negative integer"
        }
        set why [tacky_http_url_refusal $o(-url)]
        if {$why ne ""} { error "http $verb: $why" }
        # Here as well as in the transfer object: refused before a scratch
        # file is made and the note of a partial one used up (Resumable).
        $options(-owner) transfer Admit $o(-acc) [expr {[info exists o(-signin)] && $o(-signin)}]
        if {$o(-id) ne "" && [info exists Running($o(-id))]} {
            error "http $verb: $o(-id) is already running"
        }
    }

    # A Content-Type among the headers (a slot's list, a page's object) is
    # the body's type: tacky::http (tacky/http) writes that header itself and refuses it
    # as a caller's, so it moves to -type, which it fills when empty.
    method TypeFromHeaders {var} {
        upvar 1 $var o
        if {[llength $o(-headers)] % 2} { error "http: -headers must be NAME VALUE pairs" }
        set kept {}
        foreach {k v} $o(-headers) {
            if {[string equal -nocase $k content-type]} {
                if {$o(-type) eq ""} { set o(-type) $v }
                continue
            }
            lappend kept $k $v
        }
        set o(-headers) $kept
    }

    method Deadline {ms} {
        return [expr {$ms > 0 ? $ms : $BACKSTOP_MS}]
    }

    # A file of ours for bytes that cross the wire: under the cache
    # directory when there is one, the system's temporary one otherwise; the
    # user's alone (0600), and gone again when the bytes cannot be written.
    method Scratch {bytes} {
        set dir ""
        catch {set dir [$options(-owner) cget -cache-dir]}
        if {$dir ne ""} {
            set dir [file join $dir http]
            file mkdir $dir
            set ch [file tempfile path [file join $dir xfer]]
        } else {
            set ch [file tempfile path]
        }
        try {
            fconfigure $ch -translation binary
            puts -nonewline $ch $bytes
            close $ch
        } on error {err opts} {
            catch {close $ch}
            catch {file delete -- $path}
            return -options $opts $err
        }
        return $path
    }

    # An id is the host's name for the exchange: progress and cancel go by
    # it. A request without one gets a private name nobody can cancel.
    method Start {kind id dest scratch cmd ecb stall args} {
        if {$id eq ""} { set id "#[incr Anon]" }
        # -judge {ACC URL FROM}: a sticker's body is checked against what
        # FROM's share advertised for URL before it is answered (Done).
        # -resume {} or {N V}: the bytes at dest this try continues from and
        # their validator; -keep 1: a failure leaves them (Resuming).
        set judge {}
        set resume {}
        set keep 0
        while {[lindex $args 0] in {-judge -resume -keep}} {
            switch -- [lindex $args 0] {
                -judge  { set judge [lindex $args 1] }
                -resume { set resume [lindex $args 1] }
                -keep   { set keep [lindex $args 1] }
            }
            set args [lrange $args 2 end]
        }
        set Running($id) [dict create kind $kind token "" command $cmd onerror $ecb \
            dest $dest scratch $scratch timer "" stall $stall judge $judge req $args \
            keep $keep url [dict getdef $args -url ""] resume $resume restarted 0]
        if {[catch {
            set tok [$self Ask $id]
        } err opts]} {
            unset Running($id)
            return -options $opts $err
        }
        dict set Running($id) token $tok
        if {$stall} { $self Watch $id }
    }

    # The request of $id's current try: its own, from the offset it resumes.
    method Ask {id} {
        set r $Running($id)
        set extra {}
        if {[llength [dict get $r resume]] == 2} {
            lassign [dict get $r resume] offset validator
            set extra [list -offset $offset -if-range $validator]
        }
        return [$options(-owner) transfer request {*}[dict get $r req] {*}$extra \
            -progress [mymethod Progress $id] -command [mymethod Done $id]]
    }

    # The {N V} a download of $url to $dest continues from, {} for none:
    # the file -keep_partial noted for $url, still the size it was left at,
    # moved to $dest when it lies elsewhere. The note is used up: a failure
    # of this try notes it again (KeepPartial).
    method Resumable {url dest} {
        if {![info exists Kept($url)]} { return {} }
        set k $Kept($url)
        unset Kept($url)
        set path [dict get $k path]
        if {![file isfile $path] || [file size $path] != [dict get $k size]} { return {} }
        if {[file normalize $path] ne [file normalize $dest]} {
            if {[catch {file rename -force -- $path $dest}]} { return {} }
        }
        return [list [dict get $k size] [dict get $k validator]]
    }

    # Notes $r's partial file for a resume when the failure $why leaves one
    # worth continuing (Resuming): 1 when it did. $result is the
    # transfer's: its `validator` and `offset` say an answer wrote the
    # file; without them the file is as this try found it.
    method KeepPartial {r why result} {
        if {![dict get $r keep] || [dict get $r kind] ne "download"} { return 0 }
        if {$why in {"too large" "hash mismatch"} || [string match "redirect refused: *" $why]} {
            return 0
        }
        set old [dict get $r resume]
        if {[dict exists $result validator]} {
            set v [dict get $result validator]
            # A 206 that named none continues the file the old one named.
            if {$v eq "" && [dict get $result offset] > 0 && [llength $old] == 2} {
                set v [lindex $old 1]
            }
        } elseif {[llength $old] == 2} {
            set v [lindex $old 1]
        } else {
            return 0
        }
        set dest [dict get $r dest]
        if {$v eq "" || [catch {file size $dest} size] || $size == 0} { return 0 }
        set url [dict get $r url]
        unset -nocomplain Kept($url)
        if {[array size Kept] >= $KEPT_MAX} {
            set oldest [lindex [lsort -integer -index 1 [lmap {u k} [array get Kept] {
                list $u [dict get $k at]}]] 0 0]
            unset Kept($oldest)
        }
        set Kept($url) [dict create path $dest size $size validator $v \
            at [tacky::clock milliseconds]]
        jlog inform "http download: $size bytes kept for a resume"
        return 1
    }

    # $r failed with $why: its partial file kept (KeepPartial) or deleted
    # with the scratch, and the host told.
    method Fail {r why result} {
        if {[$self KeepPartial $r $why $result]} {
            $self Discard $r
        } else {
            $self Discard $r 1
        }
        $self Answer $r error $why
    }

    # $id's resume did not hold (a 416 of another length, a 206 elsewhere,
    # a file no longer the noted one): asked again from the start, once.
    # 1 when it was.
    method Restart {id r} {
        if {[dict get $r restarted] || [llength [dict get $r resume]] != 2} { return 0 }
        jlog inform "http download $id: the resume did not hold, from the start again"
        dict set r restarted 1
        dict set r resume {}
        dict set r token ""
        dict unset r stalled
        set Running($id) $r
        if {[catch {set tok [$self Ask $id]} err]} {
            unset Running($id)
            $self Discard $r 1
            $self Answer $r error $err
            return 1
        }
        dict set Running($id) token $tok
        if {[dict get $r stall]} { $self Watch $id }
        return 1
    }

    # Download $id ($r, out of Running) answered $code (429 or 503): put
    # back to be asked again after the wait (the header's rule), 1; 0 when
    # it was asked again RETRY_TRIES times already.
    method RetryLater {id r code result} {
        set tries [dict getdef $r retries 0]
        if {$tries >= $RETRY_TRIES} { return 0 }
        incr tries
        set ms [expr {$RETRY_BASE_MS << ($tries - 1)}]
        set ra [dict getdef $result retry_after ""]
        if {[string is entier -strict $ra]} {
            set ms [expr {max(min($ra, $RETRY_AFTER_MAX_S), 1) * 1000}]
        }
        # A resume's file is as it was (an answer other than 200 or 206 to
        # a Range goes to memory) and is continued; any other was written
        # with the answer's page.
        if {[llength [dict get $r resume]] != 2} { catch {file delete -- [dict get $r dest]} }
        dict set r retries $tries
        dict set r token ""
        dict unset r stalled
        dict set r timer [tacky::clock after $ms [mymethod Retry $id]]
        set Running($id) $r
        jlog inform "http download $id: HTTP $code, again in $ms ms ($tries of $RETRY_TRIES)"
        return 1
    }

    method Retry {id} {
        if {![info exists Running($id)]} return
        dict set Running($id) timer ""
        if {[catch {
            set tok [$self Ask $id]
        } err]} {
            set r $Running($id)
            unset Running($id)
            $self Discard $r 1
            $self Answer $r error $err
            return
        }
        dict set Running($id) token $tok
        if {[dict get $Running($id) stall]} { $self Watch $id }
    }

    method Watch {id} {
        catch {tacky::clock after cancel [dict get $Running($id) timer]}
        dict set Running($id) timer [tacky::clock after $STALL_MS [mymethod Stalled $id]]
    }

    method Stalled {id} {
        if {![info exists Running($id)]} return
        dict set Running($id) timer ""
        dict set Running($id) stalled 1
        $options(-owner) transfer cancel [dict get $Running($id) token]
    }

    method Progress {id tok loaded total} {
        if {![info exists Running($id)]} return
        if {[dict get $Running($id) stall]} { $self Watch $id }
        if {[dict get $Running($id) kind] eq "request"} return
        $options(-owner) emit http <Progress> -id $id -loaded $loaded -total $total
    }

    method Done {id tok result} {
        if {![info exists Running($id)]} return
        set r $Running($id)
        unset Running($id)
        catch {tacky::clock after cancel [dict get $r timer]}
        if {[dict get $result status] ne "ok"} {
            set why [dict get $result error]
            if {[dict exists $r stalled]} { set why stalled }
            if {[dict get $r kind] eq "download"
                    && ([string match "bad Content-Range: *" $why] || [string match "cannot resume *" $why])
                    && [$self Restart $id $r]} {
                return
            }
            $self Fail $r $why $result
            return
        }
        set code [dict get $result code]
        set url [dict getdef $result url ""]
        if {[dict get $r kind] ne "download"} {
            $self Discard $r
            $self Answer $r ok [dict create status $code \
                body [dict getdef $result body ""] url $url]
            return
        }
        if {$code in {429 503} && [$self RetryLater $id $r $code $result]} return
        set out [dict create status $code size 0 url $url path "" data "" resumed 0]
        set resume [dict get $r resume]
        if {$code == 416 && [llength $resume] == 2} {
            # Asked from the end of what is here: complete when the length
            # the server names is that, else from the start again. Bytes
            # kept by another call (Kept is by url) are held to this one's
            # cap: past it the file is too large here.
            set have [lindex $resume 0]
            set max [dict getdef [dict get $r req] -max-bytes 0]
            if {[string is entier -strict $max] && $max > 0 && $have > $max} {
                $self Fail $r "too large" $result
                return
            }
            if {[dict getdef $result length ""] eq $have
                    && ![catch {file size [dict get $r dest]} size] && $size == $have} {
                set code 200
                set out [dict create status 200 size 0 url $url path "" data "" resumed $have]
            } elseif {[$self Restart $id $r]} {
                return
            }
        }
        if {$code == 206 && [llength $resume] == 2} {
            dict set out resumed [dict getdef $result offset 0]
        }
        if {$code < 200 || $code >= 300} {
            # An error page is not the file that was asked for.
            $self Discard $r 1
            $self Answer $r ok $out
            return
        }
        set dest [dict get $r dest]
        if {[$self Mismatch [dict get $r judge] $dest]} {
            $self Discard $r 1
            $self Answer $r error "hash mismatch"
            return
        }
        if {[catch {
            dict set out size [file size $dest]
            if {[dict get $r scratch] ne ""} {
                set ch [open $dest rb]
                dict set out data [read $ch]
                close $ch
            } else {
                dict set out path $dest
            }
        } err]} {
            $self Discard $r 1
            $self Answer $r error "reading the answer: $err"
            return
        }
        $self Discard $r
        unset -nocomplain Kept([dict get $r url])
        $self Answer $r ok $out
    }

    method Answer {r how value} {
        if {$how eq "ok"} {
            {*}[dict get $r command] $value
        } elseif {[dict get $r onerror] ne ""} {
            ::tacky::xmpp::refusal::coded [expr {$value eq "account disabled" ? {TACKY ACCOUNT DISABLED} : {}}] \
                {*}[dict get $r onerror] $value
        }
    }

    # Our scratch file always goes; the host's download path too when the
    # exchange failed ($dest 1), so a partial file is never taken for one.
    method Discard {r {dest 0}} {
        if {[dict get $r scratch] ne ""} { catch {file delete -- [dict get $r scratch]} }
        if {$dest && [dict get $r kind] eq "download" && [dict get $r dest] ne ""} {
            catch {file delete -- [dict get $r dest]}
        }
    }

    # As autofetch.tcl's gate has it: any host when the reader
    # allowed it, else the account's domain or a subdomain of it.
    # Why an automatic fetch of $url for $acc, sent by $from, is not made,
    # "" when it is: the gate autofetch.tcl's AutofetchRefusal keeps for `file
    # download -auto`. `attachment_autofetch` never refuses all; otherwise
    # the sender must be one the policy admits -- under `contacts` (the
    # default) a mutual contact (subscription both),
    # ourselves, or a trusted sender (in a room the
    # occupant judged by the real JID the room shows, autofetch.tcl
    # AdmitsSender), which only the account's client can tell, so without a
    # client built or a sender named it is refused -- wherever the url is,
    # and the url on the account's own server (its domain or below) unless
    # `attachment_autofetch_foreign` allows any.
    method AutofetchRefusal {acc url from {occId ""}} {
        set v ""
        catch {set v [$options(-owner) setting get -key attachment_autofetch]}
        set policy [tacky_autofetch_policy $v]
        if {$policy eq "never"} { return "attachment_autofetch is never" }
        if {$policy eq "contacts"} {
            set client ""
            catch {set client [$options(-owner) account live_client -acc $acc]}
            if {$from eq "" || $client eq ""
                    || [catch {$client file AdmitsSender $from $occId} is] || !$is} {
                return "[expr {$from eq "" ? "no sender named" : "$from is not a mutual contact"}]\
                    (attachment_autofetch is contacts)"
            }
        }
        if {![$self AutofetchHostAllowed $acc $url]} {
            return "[attachment_url_host $url] is outside the account's domain"
        }
        return ""
    }

    # Why an automatic sticker fetch of $url for $acc, sent by $from, is not
    # made, "" when it is: `attachment_autofetch_stickers` contacts (unset,
    # the default; the older `everyone` and any unknown value too) a mutual
    # contact (subscription both) or ourselves
    # wherever the URL is, anyone any sender, never none; https only (an
    # aesgcm:// share is fetched by its https form). The dial to the public internet only is the transfer's.
    method StickerRefusal {acc url from {occId ""}} {
        set v ""
        catch {set v [$options(-owner) setting get -key attachment_autofetch_stickers]}
        set policy [tacky_autofetch_policy $v]
        if {$policy eq "never"} { return "attachment_autofetch_stickers is never" }
        if {![regexp -nocase {^https://} $url]} { return "a sticker is fetched over https only" }
        if {$policy eq "anyone"} { return "" }
        # The sender is judged wherever the url is, as in AutofetchRefusal: a
        # stranger's sticker on our own server is not fetched under `contacts`
        # either.
        set client ""
        catch {set client [$options(-owner) account live_client -acc $acc]}
        if {$from eq "" || $client eq ""
                || [catch {$client file AdmitsSender $from $occId} is] || !$is} {
            return "[expr {$from eq "" ? "no sender named" : "$from is not a mutual contact"}]\
                (attachment_autofetch_stickers is contacts)"
        }
        return ""
    }

    # Whether the sticker body at $path is not what its sender's share
    # advertised ($judge {ACC URL FROM}, hashes.tcl HashVerdictFile): 1 only
    # for a mismatch; no judge, no live client, no share hash is 0.
    method Mismatch {judge path} {
        if {[llength $judge] != 3} { return 0 }
        lassign $judge acc url from
        set client ""
        catch {set client [$options(-owner) account live_client -acc $acc]}
        if {$client eq "" || [catch {$client file HashVerdictFile $url $from $path} v]} { return 0 }
        return [expr {$v eq "mismatch"}]
    }

    # The redirect rule of an automatic download: within the account's own
    # server as it began, beyond it (under attachment_autofetch_foreign)
    # public-only from that hop on, else refused (autofetch.tcl AutofetchHop).
    method AutofetchHop {acc url} {
        if {[host_within [attachment_url_host $url] [jid domain $acc]]} { return 1 }
        if {[$self AutofetchHostAllowed $acc $url]} { return public }
        return 0
    }

    # A sealed download's redirect rule: from beyond the account's own server
    # on, public-only.
    method SealedHop {acc url} {
        expr {[host_within [attachment_url_host $url] [jid domain $acc]] ? 1 : "public"}
    }

    method AutofetchHostAllowed {acc url} {
        if {![catch {$options(-owner) setting get -key attachment_autofetch_foreign} v]
                && [string is boolean -strict $v] && $v} {
            return 1
        }
        return [host_within [attachment_url_host $url] [jid domain $acc]]
    }
}

# Why a URL is refused, "" when it is not: https anywhere, http only to this
# machine (a broker on a developer's loopback, the test servers).
proc tacky_http_url_refusal {url} {
    if {![regexp -nocase {^(https?)://([^/?#]*)} $url -> scheme auth]} {
        return "only https URLs: $url"
    }
    if {[string tolower $scheme] eq "https"} { return "" }
    set host [lindex [split $auth @] end]
    if {[string match {\[*} $host]} {
        set host [string range $host 0 [string first "\]" $host]]
    } else {
        set host [lindex [split $host :] 0]
    }
    set host [string tolower $host]
    if {$host in {localhost {[::1]}}
            || [regexp {^127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$} $host]} {
        return ""
    }
    return "plain http only to this machine: $url"
}

# Whether $to has $from's scheme, host and port (an upload's redirect rule).
proc tacky_http_same_origin {from to} {
    set a [tacky_http_origin $from]
    expr {$a ne "" && $a eq [tacky_http_origin $to]}
}

proc tacky_http_origin {url} {
    if {![regexp -nocase {^(https?)://([^/?#]*)} $url -> scheme auth]} { return "" }
    set scheme [string tolower $scheme]
    set hostport [string tolower [lindex [split $auth @] end]]
    if {[regexp {^(\[[^\]]*\])(?::(\d+))?$} $hostport -> host port]
            || [regexp {^([^:\[\]]*)(?::(\d+))?$} $hostport -> host port]} {
        if {$port eq ""} { set port [expr {$scheme eq "https" ? 443 : 80}] }
        return $scheme://$host:$port
    }
    return ""
}
