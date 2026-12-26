# A download, from its arguments to bytes in a .part: one under way joined,
# what is here already served, else fetched, asked again when the server says
# later, and a start that stopped short kept for the next time.

tacky::type tacky_file_downloads {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes
    # Its registry of transfers (transfers.tcl).
    option -transfers -readonly yes

    variable client
    variable facade
    variable transfers

    # The .part files of downloads that stopped short (a stall, a network
    # error, a cancel) and may be resumed: .part path -> {size N validator V
    # fetchurl U at MS} (KeepPartial, StartFetch). At most PARTIALS_MAX, the
    # oldest deleted; all of them deleted with the module.
    variable Partials -array {}
    # A download answered 429 or 503 (M5 of the gateway review: a
    # gateway's per-account stream cap, a limiter before it, a service
    # restarting) is asked again after the answer's Retry-After, at most
    # RETRY_AFTER_MAX_S, or RETRY_BASE_MS doubling when it names none (the
    # host backend never does), RETRY_TRIES times; 1 when it will be. The
    # wait is the transfer's timer, so a cancel or the end stops it, and
    # the host sees the transfer go on, never failed in between.
    typevariable RETRY_TRIES 2
    typevariable RETRY_AFTER_MAX_S 60

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
        set transfers $options(-transfers)
    }

    # The starts kept go with the module.
    method partialsGone {} {
        foreach part [array names Partials] { catch {file delete -- $part} }
    }

    # Whether the .part of the download $t ended short is kept for a resume
    # (Partials): OnDownloaded marked it (`keeppart`, the validator its
    # answer named), and it holds bytes. A kept one is noted, the oldest
    # past PARTIALS_MAX deleted.
    method KeepPartial {t} {
        set v [dict getdef $t keeppart ""]
        set part [dict get $t tmpfile]
        if {$v eq "" || [dict get $t direction] ne "download"
                || [catch {file size $part} size] || $size == 0} {
            return 0
        }
        unset -nocomplain Partials($part)
        if {[array size Partials] >= $::tacky_file::PARTIALS_MAX} {
            set oldest [lindex [lsort -integer -index 1 [lmap {p k} [array get Partials] {
                list $p [dict get $k at]}]] 0 0]
            catch {file delete -- $oldest}
            unset Partials($oldest)
        }
        set Partials($part) [dict create size $size validator $v \
            fetchurl [dict getdef $t fetchurl ""] at [tacky::clock milliseconds]]
        jlog inform "download of [log_url [dict get $t url]] stopped at $size bytes, kept for a resume"
        return 1
    }

    # Resolve a download from one of our own files, served where it lies:
    # plaintext by definition, so it has a path.
    method ServeLocal {srcKey src cmd err} {
        set id [$transfers NewTransfer download $srcKey]
        $transfers AddWaiter $id $cmd $err
        $transfers set $id localpath $src
        $transfers set $id verified 1
        $transfers Terminal $id done
    }

    # Resolve a download from the cached copy of a url, plaintext or
    # ciphertext at rest; the setting is applied to it first (Settle).
    method ServeCached {srcKey full cmd err} {
        set id [$transfers NewTransfer download $srcKey]
        $transfers AddWaiter $id $cmd $err
        if {[catch {$facade Settle $full $srcKey} err]} {
            $transfers Terminal $id failed "at rest: $err"
            return
        }
        $self Finish $id $full
    }

    # The tail every resolved download of a cached copy shares: the path of
    # the file at $full when it is plaintext, the flag when not, then done.
    method Finish {id full} {
        if {![$transfers holds $id]} return
        set url [$transfers get $id url]
        set hash [$facade UrlHash $url]
        set row [$facade AttachKeyRow $hash]
        if {$row eq {}} {
            $transfers set $id localpath $full
        } else {
            $transfers set $id encrypted 1
        }
        $transfers set $id verified [$facade Verified $hash]
        $transfers Terminal $id done
    }

    method download {args} { $self Download 0 {*}$args }

    # A download under a size cap of the caller's (CAP bytes, 0 none) on
    # top of the automatic one: matrix.tcl's fetch of a received event's
    # thumbnail, an automatic download whose most is the thumbnail's own
    # limit. Not a host's method.
    method DownloadCapped {cap args} { $self Download $cap {*}$args }

    method Download {cap args} {
        array set opts {-url "" -path "" -command "" -onerror "" -auto 0 -from ""
            -occupant_id ""}
        array set opts $args
        set url $opts(-url)
        set cmd $opts(-command)
        set err $opts(-onerror)
        set srcKey [$facade SourceKey $opts(-url) $opts(-path)]

        # Join an in-flight download of the same source. The user's own
        # download that joins an automatic one lifts the autofetch gates from
        # it (LiftAutofetch): what the user asked for is never gated.
        set live [$transfers underway $srcKey]
        if {$live ne ""} {
            $transfers AddWaiter $live $cmd $err
            if {!$opts(-auto) && [$transfers get $live auto]} {
                $self LiftAutofetch $live
            }
            return
        }

        # Our own file, while we still have it, is served where it lies.
        if {$opts(-path) ne "" && [file isfile $opts(-path)]} {
            $self ServeLocal $srcKey $opts(-path) $cmd $err
            return
        }

        # A url is peer data: it names our cache entry by hash, and is never
        # opened where it points. A direct transfer's `p2p:` url names a
        # cached copy or nothing: it is never fetched.
        if {[is_p2p_url $url]} {
            set full [$facade AttachPath $url]
            set id [$transfers NewTransfer download $srcKey]
            $transfers AddWaiter $id $cmd $err
            if {[file isfile $full]} {
                if {[catch {$facade Settle $full $url} err]} {
                    $transfers Terminal $id failed "at rest: $err"
                    return
                }
                $self Finish $id $full
            } else {
                $transfers Terminal $id failed "not received on this device"
            }
            return
        }

        # A file of a scheme only its owner can fetch and open (is_carried_url):
        # the cached copy, else the owner is asked where the bytes are
        # (`fileSource`), and that url, judged by the autofetch gates once it
        # is known, is fetched; what the owner said of it opens it as it
        # lands (landing.tcl).
        if {[is_carried_url $url]} {
            set full [$facade AttachPath $url]
            if {[file isfile $full]} {
                $self ServeCached $srcKey $full $cmd $err
                return
            }
            set max [download_cap [expr {$opts(-auto) ? [$facade AutofetchMax] : 0}] $cap]
            set id [$transfers NewTransfer download $srcKey "" $max]
            $transfers AddWaiter $id $cmd $err
            $transfers set $id auto [expr {$opts(-auto) ? 1 : 0}] from $opts(-from) occupant_id $opts(-occupant_id)
            set owner [$client ask of fileSource $url]
            # Fetched by itself only as its owner has it: a stranger's url
            # could have a gateway of ours fetch from where they chose. A
            # download the user asks for goes.
            if {$opts(-auto)} {
                set refusal [if {$owner eq "" || [catch {{*}$owner refusesAuto $opts(-from)} why]} {
                    string cat autofetch-blocked
                } else {
                    string cat $why
                }]
                if {$refusal eq "" && [$facade AutofetchPolicy] eq "never"} { set refusal autofetch-blocked }
                if {$refusal ne ""} {
                    $transfers Terminal $id idle $refusal
                    return
                }
            }
            if {$owner eq ""} {
                $transfers Terminal $id failed "unsupported url scheme"
                return
            }
            $transfers runs $srcKey $id
            $transfers set $id tmpfile $full.part
            $transfers EmitUpdate $id
            if {[catch {{*}$owner source [mymethod OnSource $id $full $owner]} why]} {
                $transfers Terminal $id failed "download: $why"
            }
            return
        }

        # Past the local file a url is the only source left, including for a
        # send whose file has since been deleted. One we cannot fetch ends here.
        if {![is_remote_attachment_url $url]} {
            set id [$transfers NewTransfer download $srcKey]
            $transfers AddWaiter $id $cmd $err
            $transfers Terminal $id failed [expr {$url eq ""
                ? "file not readable" : "unsupported url scheme"}]
            return
        }

        # A url is peer data: it names our cache entry by hash, and is never
        # opened where it points.
        set full [$facade AttachPath $url]
        if {[file isfile $full]} {
            $self ServeCached $srcKey $full $cmd $err
            return
        }

        # Gated below the on-disk lookups: tightening the policy must not blank
        # an image already fetched.
        if {$opts(-auto)} {
            set refusal [$facade AutofetchRefusal $url $opts(-from) $opts(-occupant_id)]
            if {$refusal ne ""} {
                set id [$transfers NewTransfer download $srcKey]
                $transfers AddWaiter $id $cmd $err
                $transfers Terminal $id idle $refusal
                return
            }
        }

        # Fresh remote download. An aesgcm:// URL fetches its https:// form;
        # the ciphertext lands in .part and is decrypted in OnDownloaded.
        set max [download_cap [expr {$opts(-auto) ? [$facade AutofetchMax] : 0}] $cap]
        set id [$transfers NewTransfer download $srcKey "" $max]
        $transfers AddWaiter $id $cmd $err
        $transfers set $id auto [expr {$opts(-auto) ? 1 : 0}]
        $transfers set $id from $opts(-from)
        $transfers set $id occupant_id $opts(-occupant_id)
        $transfers runs $srcKey $id
        set fetchUrl $url
        set parsed [aesgcm_parse $url]
        set cbc [aescbc_parse $url]
        if {$parsed ne ""} {
            lassign $parsed fetchUrl iv key
            $transfers set $id mediakey $key
            $transfers set $id mediaiv  $iv
        } elseif {$cbc ne ""} {
            lassign $cbc fetchUrl iv key
            $transfers set $id cbckey $key
            $transfers set $id cbciv  $iv
        } elseif {[is_media_key_url $url]} {
            # The scheme with no key that could open what it names: nothing
            # to fetch, as for a scheme we do not fetch at all.
            $transfers Terminal $id failed "malformed [lindex [split $url :] 0] url"
            return
        }
        file mkdir [file dirname $full]
        # Terminal drops tmpfile, covering every failure path including an
        # abort from inside ProgressCb. The backend owns the file while it
        # runs: opened by the request, closed before -command runs, or by
        # cancel. The size cap goes along as -max-bytes so a backend stops
        # reading at it; ProgressCb judges the Content-Length first.
        $transfers set $id tmpfile $full.part
        $transfers set $id fetchurl $fetchUrl
        $transfers EmitUpdate $id
        $self StartFetch $id $full
    }

    # The GET of a fresh download, with the gates its transfer carries: the
    # size cap (maxbytes) and, for an automatic fetch, the redirect rule.
    # An automatic fetch may be redirected only within the autofetch gate:
    # each hop is judged before it is dialed (the builtin backend), so no
    # connection is made to a host the gate refuses. The user's own download
    # follows any redirect.
    #
    # An automatic fetch from anywhere but our own server (the account's
    # domain or below, which attachment_autofetch_foreign opens up) is
    # public-only too (httptransfer.tcl -public: https, no address of this
    # device or a private network, every redirect hop the same, never
    # through a proxy), so a contact's share cannot make the client GET
    # http://127.0.0.1:PORT/... or probe the LAN on arrival. Our own server
    # may be on a LAN or this machine (a self-hosted or test server) and is
    # the one host trusted for it; a redirect from it to any other host
    # makes the rest of the fetch public-only (AutofetchHop). The
    # user's own tap is not gated: it may fetch what it names, plain http
    # and private addresses included, as a browser would.
    method StartFetch {id full} {
        set t [$transfers get $id]
        set rule {}
        if {[dict get $t auto]} {
            set rule [list -redirect-allowed [list $facade AutofetchHop]]
            if {![$facade OwnHost [dict get $t fetchurl]]} { lappend rule -public 1 }
        }
        # The .part an earlier try of the same fetch left (KeepPartial) is
        # continued from its end: its ciphertext or bytes resumed as bytes,
        # and judged, decrypted and checked whole in OnDownloaded as any.
        $transfers set $id resume {}
        if {[info exists Partials($full.part)]} {
            set k $Partials($full.part)
            unset Partials($full.part)
            if {[dict get $k fetchurl] eq [dict get $t fetchurl]
                    && ![catch {file size $full.part} size] && $size == [dict get $k size]} {
                $transfers set $id resume [list $size [dict get $k validator]]
                lappend rule -offset $size -if-range [dict get $k validator]
            }
        }
        if {[catch {
            $transfers Watch $id
            set tok [$transfers Transfer request -method GET -url [dict get $t fetchurl] \
                -file $full.part -timeout $::tacky_file::BACKSTOP_MS -max-bytes [dict get $t maxbytes] \
                -progress [list $transfers ProgressCb $id] {*}$rule \
                -sealed [dict getdef $t sealed 0] \
                -command [list $facade OnDownloaded $id $full]]
            $transfers set $id httptoken $tok
        } err]} {
            $transfers Terminal $id failed [if {$err eq "account disabled"} {string cat $err} else {string cat "download: $err"}]
        }
    }

    method RetryLater {id full result} {
        set tries [$transfers getor $id retries 0]
        if {$tries >= $RETRY_TRIES} { return 0 }
        $transfers set $id retries [incr tries]
        set ms [expr {$::tacky_file::RETRY_BASE_MS << ($tries - 1)}]
        set ra [dict getdef $result retry_after ""]
        if {[::tacky::xmpp::isint $ra]} {
            set ms [expr {max(min($ra, $RETRY_AFTER_MAX_S), 1) * 1000}]
        }
        jlog inform "download of [log_url [$transfers get $id url]]: HTTP [dict get $result code], again in $ms ms ($tries of $RETRY_TRIES)"
        # A resume's .part is as it was (an answer other than 200 or 206 to
        # a Range is not written to it) and is continued by the next ask.
        set resume [$transfers getor $id resume {}]
        if {[llength $resume] == 2} {
            set Partials($full.part) [dict create size [lindex $resume 0] \
                validator [lindex $resume 1] fetchurl [$transfers get $id fetchurl] \
                at [tacky::clock milliseconds]]
        } else {
            catch {file delete -- $full.part}
        }
        $transfers set $id httptoken ""
        catch {tacky::clock after cancel [$transfers get $id timer]}
        $transfers set $id timer [tacky::clock after $ms [mymethod Refetch $id [$transfers get $id serial] $full]]
        return 1
    }

    method Refetch {id serial full} {
        if {![$transfers Current $id $serial]} return
        $transfers set $id timer ""
        $transfers set $id loaded 0
        $transfers set $id lastfrac -1
        $self StartFetch $id $full
    }

    # A download that ended short ($result an error, $why its words): its
    # .part marked to be kept for a resume (Terminal, KeepPartial) when the
    # end was a stall, a cancel, a timeout or the network, and an answer
    # named a validator for what it wrote (httptransfer.tcl's `validator`), or
    # the .part this try resumed is as it was. Not for an end of the gates'
    # (the size cap, a refused redirect) nor for one a check of the whole
    # made.
    method MarkPartial {id result why} {
        set t [$transfers get $id]
        set reason [dict get $t abortreason]
        if {$reason ni {"" cancelled timeout}} return
        if {$why eq "too large" || [string match "redirect refused: *" $why]} return
        set old [dict getdef $t resume {}]
        if {[dict exists $result validator]} {
            set v [dict get $result validator]
            if {$v eq "" && [dict getdef $result offset 0] > 0 && [llength $old] == 2} {
                set v [lindex $old 1]
            }
        } elseif {[llength $old] == 2} {
            set v [lindex $old 1]
        } else {
            return
        }
        if {$v ne ""} { $transfers set $id keeppart $v }
    }

    # OWNER's word on where a file of its scheme is: {ok ANSWER} or {error
    # TEXT}. ANSWER is a dict: `url` (fetched), `size` (0: not known), `opens`
    # 1 when the bytes are ciphertext it opens (`OWNER open PART ANSWER`),
    # `asis` 1 when they are kept as they came, as any plain share, `sealed` 1
    # for a transfer known to move ciphertext alone (httptransfer.tcl
    # -sealed); what else it holds is the owner's.
    method OnSource {id full owner verdict answer} {
        if {![$transfers holds $id]} return
        if {$verdict ne "ok"} {
            $transfers Terminal $id failed $answer
            return
        }
        set t [$transfers get $id]
        set u [dict get $answer url]
        if {[dict get $t auto]} {
            set refusal [$facade AutofetchRefusal $u [dict get $t from] [dict get $t occupant_id]]
            if {$refusal ne ""} {
                $transfers Terminal $id idle $refusal
                return
            }
            if {[dict get $t maxbytes] > 0 && [dict get $answer size] > [dict get $t maxbytes]} {
                $transfers Terminal $id idle autofetch-too-large
                return
            }
        }
        $transfers set $id fetchurl $u sealed [dict getdef $answer sealed 0] owner $owner answer $answer
        file mkdir [file dirname $full]
        $self StartFetch $id $full
    }

    # The user asked for a file an automatic fetch is already getting: the
    # fetch becomes the user's, with no size cap and no foreign-host rule.
    # The backend was given those gates with
    # the request, so the request is withdrawn silently and made again under
    # the same transfer id; the host sees one transfer start over.
    method LiftAutofetch {id} {
        $transfers set $id auto 0
        $transfers set $id maxbytes 0
        set tok [$transfers get $id httptoken]
        if {$tok eq "" || ![$transfers has $id fetchurl]} return
        $transfers set $id httptoken ""
        catch {$transfers Transfer forget $tok}
        $transfers set $id loaded 0
        $transfers set $id lastfrac -1
        $self StartFetch $id [file rootname [$transfers get $id tmpfile]]
    }
}
namespace eval ::tacky_file_downloads { namespace path [list ::tacky_file {*}[namespace path]] }
