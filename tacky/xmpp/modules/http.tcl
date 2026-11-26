# tacky_http -- the HTTP a host asks Tacky to make (TRANSFER.md §8, §10).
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
#       ?-body TEXT? ?-type MIME? ?-timeout_ms MS? ?-acc JID? ?-id ID?
#       -command CB ?-onerror ECB?
#         -> {status N body TEXT url U}: any completed exchange, any status
#            (the caller judges it), the body as text, a mebibyte at most.
#   tacky http upload   -id ID -url U ?-method PUT|POST? (-path FILE | -data BYTES)
#       ?-headers {...}? ?-type MIME? ?-timeout_ms MS? ?-acc JID?
#       -command CB ?-onerror ECB?
#         -> {status N body TEXT url U}
#   tacky http download -id ID -url U ?-path FILE? ?-max_bytes N? ?-headers {...}?
#       ?-timeout_ms MS? ?-acc JID? ?-auto 0|1? ?-from JID? ?-occupant_id ID?
#       ?-sticker 0|1?
#       -command CB ?-onerror ECB?
#         -> {status N size N url U path FILE data BYTES}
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
# the answer says the status, and `size` is 0. The rules:
#
# - https, or http to this machine (127.0.0.0/8, ::1, localhost) only:
#   nothing a host asks for goes out in the clear, and redirects never go
#   down from https (tacky/http, url.tcl and redirect.tcl).
# - `-acc` makes the exchange that account's: its certificate answers
#   apply, and a certificate its TLS refuses is `account
#   <CertificateUntrusted>` (source https). Without it the installation's
#   answers apply and a refusal is `setting <CertificateUntrusted>`.
# - An upload follows a redirect only within its origin (the slot's bytes
#   and headers belong to the host that issued the slot); a download or a
#   request follows any, ten deep. `-auto 1` marks an automatic fetch: the
#   sender (-from) must be one `attachment_autofetch` admits (under
#   contacts, the default, a contact or ourselves, wherever the URL is; a
#   room's occupant (-from room/nick, -occupant_id the message's) as the
#   contact the room shows behind them, and a sender the user trusts for
#   auto-download as a contact, since 1.3.0-beta6 (file.tcl AdmitsSender);
#   anyone admits any sender), and the URL and
#   every redirect must be the account's domain or below it unless
#   `attachment_autofetch_foreign` allows any host (MEDIA.md §5.4, the gate
#   file.tcl applies to its own downloads), and a refused hop is never
#   dialed.
# - `-auto 1 -sticker 1` is an automatic sticker fetch (the user,
#   2026-10-27: stickers get an auto-download choice of their own): judged
#   by `attachment_autofetch_stickers` (contacts, the default since 1.2.2:
#   a sender who is a contact or ourselves, wherever the URL is; never;
#   anyone: any sender) in place of attachment_autofetch and
#   attachment_autofetch_foreign. It is
#   https only, at most STICKER_MAX bytes whatever -max_bytes says, made to
#   the public internet only (no proxy; no address of this device or of a
#   private, shared, link-local or unique-local network, a redirect's
#   neither: tacky/http's `public`), and a body that does not hash to what
#   the sender's share advertised (file.tcl HashVerdictFile) is refused as
#   "hash mismatch" with nothing kept.
# - An upload or a download with no -timeout_ms runs as long as bytes move:
#   STALL_MS with no progress ends it ("stalled").
# - A download answered 429 or 503 (a gateway's or a limiter's "busy") is
#   asked again after the answer's Retry-After (1 to RETRY_AFTER_MAX_S
#   seconds), or RETRY_BASE_MS doubling when it names none, RETRY_TRIES
#   times, as file.tcl's own downloads are (since 1.2.14; M-11 of the
#   tackygram 0.5 audit: a host's attachment came here, where nothing was
#   asked again); the last answer is the host's. A cancel while it waits
#   ends it "cancelled".
# - A Content-Type among an upload's or a request's -headers is its -type
#   (when -type is empty); the header itself is the client's to write.
# - Under a certificate only an exception of the account's let through (a
#   pin does not count), a request or upload that would send a credential
#   (an Authorization, Proxy-Authorization or Cookie header, or a body with
#   an OAuth secret: the SSO broker's code exchange) fails with "the
#   server's certificate is accepted only by an exception; no credential is
#   sent over it" before any of it goes out: tacky/http's exception rule,
#   the session's own (session/sasl.tcl, R3).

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

    # id -> {kind token command onerror dest scratch timer stall ?stalled?}
    variable Running -array {}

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
    method request {args} {
        array set o [$self Options request {-method GET -url "" -headers {} -body ""
            -type "" -timeout_ms "" -acc "" -id ""} $args]
        if {$o(-timeout_ms) eq ""} { set o(-timeout_ms) $DEFAULT_TIMEOUT_MS }
        $self Check request o
        $self TypeFromHeaders o
        $self Start request $o(-id) "" "" $o(-command) $o(-onerror) 0 \
            -method $o(-method) -url $o(-url) -headers $o(-headers) \
            -body $o(-body) -type $o(-type) -timeout $o(-timeout_ms) \
            -max-bytes $MAX_BODY -acc $o(-acc)
        return
    }

    method upload {args} {
        array set o [$self Options upload {-method PUT -url "" -path "" -data ""
            -headers {} -type "" -timeout_ms 0 -acc "" -id ""} $args]
        if {$o(-id) eq ""} { error "http upload: -id is required" }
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
            set scratch [$self Scratch $o(-data)]
            set src $scratch
        }
        # The slot is the origin's: its bytes and its headers go nowhere else.
        if {[catch {
            $self Start upload $o(-id) "" $scratch $o(-command) $o(-onerror) \
                [expr {$o(-timeout_ms) == 0}] \
                -method $o(-method) -url $o(-url) -file $src -headers $o(-headers) \
                -type $o(-type) -timeout [$self Deadline $o(-timeout_ms)] -acc $o(-acc) \
                -redirect-allowed [list tacky_http_same_origin $o(-url)]
        } err opts]} {
            if {$scratch ne ""} { catch {file delete -- $scratch} }
            return -options $opts $err
        }
        return
    }

    method download {args} {
        array set o [$self Options download {-url "" -path "" -max_bytes 0 -headers {}
            -timeout_ms 0 -acc "" -auto 0 -from "" -occupant_id "" -sticker 0 -id ""} $args]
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
            # Beyond the account's own server, public-only (file.tcl
            # StartFetch has the rule; audit M5, 2026-10-27): an avatar by
            # url and a host's -auto download alike. A redirect beyond it
            # makes the rest public-only too (AutofetchHop, audit delta D1).
            if {![host_within [attachment_url_host $o(-url)] [jid domain $o(-acc)]]} {
                lappend rule -public 1
            }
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
        if {[catch {
            $self Start download $o(-id) $dest $scratch $o(-command) $o(-onerror) \
                [expr {$o(-timeout_ms) == 0}] -judge $judge \
                -method GET -url $o(-url) -file $dest -headers $o(-headers) \
                -timeout [$self Deadline $o(-timeout_ms)] -max-bytes $max \
                -acc $o(-acc) {*}$rule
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
            $self Discard $r 1
            $self Answer $r error cancelled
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
        if {$o(-acc) ne "" && ![$options(-owner) account exists -acc $o(-acc)]} {
            error "http $verb: no such account: $o(-acc)"
        }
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
    # directory when there is one, the system's temporary one otherwise.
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
        fconfigure $ch -translation binary
        puts -nonewline $ch $bytes
        close $ch
        return $path
    }

    # An id is the host's name for the exchange: progress and cancel go by
    # it. A request without one gets a private name nobody can cancel.
    method Start {kind id dest scratch cmd ecb stall args} {
        if {$id eq ""} { set id "#[incr Anon]" }
        # -judge {ACC URL FROM}: a sticker's body is checked against what
        # FROM's share advertised for URL before it is answered (Done).
        set judge {}
        if {[lindex $args 0] eq "-judge"} {
            set judge [lindex $args 1]
            set args [lrange $args 2 end]
        }
        set Running($id) [dict create kind $kind token "" command $cmd onerror $ecb \
            dest $dest scratch $scratch timer "" stall $stall judge $judge req $args]
        if {[catch {
            set tok [$options(-owner) transfer request {*}$args \
                -progress [mymethod Progress $id] -command [mymethod Done $id]]
        } err opts]} {
            unset Running($id)
            return -options $opts $err
        }
        dict set Running($id) token $tok
        if {$stall} { $self Watch $id }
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
        catch {file delete -- [dict get $r dest]}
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
            set tok [$options(-owner) transfer request {*}[dict get $Running($id) req] \
                -progress [mymethod Progress $id] -command [mymethod Done $id]]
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
            $self Discard $r 1
            $self Answer $r error $why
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
        set out [dict create status $code size 0 url $url path "" data ""]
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
        $self Answer $r ok $out
    }

    method Answer {r how value} {
        if {$how eq "ok"} {
            {*}[dict get $r command] $value
        } elseif {[dict get $r onerror] ne ""} {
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

    # MEDIA.md §5.4, as file.tcl's gate has it: any host when the reader
    # allowed it, else the account's domain or a subdomain of it.
    # Why an automatic fetch of $url for $acc, sent by $from, is not made,
    # "" when it is: the gate file.tcl's AutofetchRefusal keeps for `file
    # download -auto`. `attachment_autofetch` never refuses all; otherwise
    # the sender must be one the policy admits -- under `contacts` (the
    # default) a mutual contact (subscription both, since 1.2.5),
    # ourselves, or a trusted sender (since 1.3.0-beta6; in a room the
    # occupant judged by the real JID the room shows, file.tcl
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
    # the default since 1.2.2; the older `everyone` and any unknown value
    # too) a mutual contact (subscription both, since 1.2.5) or ourselves
    # wherever the URL is, anyone any sender, never none; https only (an
    # aesgcm:// share is fetched by its https form). The dial to the public internet only is the transfer's.
    method StickerRefusal {acc url from {occId ""}} {
        set v ""
        catch {set v [$options(-owner) setting get -key attachment_autofetch_stickers]}
        set policy [tacky_autofetch_policy $v]
        if {$policy eq "never"} { return "attachment_autofetch_stickers is never" }
        if {![regexp -nocase {^https://} $url]} { return "a sticker is fetched over https only" }
        if {$policy eq "anyone"} { return "" }
        # The sender is judged wherever the url is (audit L1, 2026-10-27, as
        # AutofetchRefusal since 42afa22f): a stranger's sticker on our own
        # server is not fetched under `contacts` either.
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
    # advertised ($judge {ACC URL FROM}, file.tcl HashVerdictFile): 1 only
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
    # public-only from that hop on, else refused (file.tcl AutofetchHop).
    method AutofetchHop {acc url} {
        if {[host_within [attachment_url_host $url] [jid domain $acc]]} { return 1 }
        if {[$self AutofetchHostAllowed $acc $url]} { return public }
        return 0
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
