# An upload, from a file to the url it is had at: a gateway's own service first
# where the chat is behind one, else ours; encrypted when the chat is; and what
# is tried once more when the PUT is refused.

tacky::type tacky_file_uploads {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes
    # Its registry of transfers (transfers.tcl).
    option -transfers -readonly yes

    variable client
    variable facade
    variable transfers


    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
        set transfers $options(-transfers)
    }

    method upload {args} { $self Upload 0 {*}$args }

    # matrix.tcl's upload of a ciphertext it made (a Megolm or Matrix
    # EncryptedFile, the key kept apart): the PUT goes as a sealed transfer
    # (httptransfer.tcl -sealed), which a host that moves no other file (the
    # browser worker's, -transfer-sealed) moves. Not a host's method: what a
    # host uploads is its own business.
    method UploadSealed {args} { $self Upload 1 {*}$args }

    method Upload {sealed args} {
        array set opts {-id "" -path "" -name "" -command "" -onerror "" -encrypt 0 -peer ""
            -hide "" -data ""}
        array set opts $args
        $self DropPersonal upload opts
        set id $opts(-id)
        set path $opts(-path)
        set cmd $opts(-command)

        set id [$transfers NewTransfer upload "" $id]
        # -data (since 1.4.0): the bytes from a host that keeps them itself
        # (the browser build's page), staged as a file under the cache dir
        # for the way a path goes, at most UPLOAD_DATA_MAX bytes, and
        # deleted when the upload ends (Terminal).
        if {$path eq "" && $opts(-data) ne ""} {
            set n [string length $opts(-data)]
            if {$n > $::tacky_file::UPLOAD_DATA_MAX} {
                $transfers AddWaiter $id $cmd $opts(-onerror)
                $transfers Terminal $id failed "data too large ($n > $::tacky_file::UPLOAD_DATA_MAX)"
                return
            }
            if {[catch {$facade StageData $id $opts(-data)} path]} {
                $transfers AddWaiter $id $cmd $opts(-onerror)
                $transfers Terminal $id failed "data not staged: $path"
                return
            }
            $transfers set $id stagefile $path
            if {$opts(-name) eq ""} { set opts(-name) upload.bin }
        }
        $transfers set $id sealed $sealed
        # -onerror hears why a failed upload failed (Terminal's words);
        # without it -command hears "".
        $transfers AddWaiter $id $cmd $opts(-onerror)
        # Named on every <Update>, the failure below's included: a host
        # tells by it which of its files is gone.
        $transfers set $id localpath $path
        # -hide: how much of an encrypted file's name and
        # type its slot hides (upload_hidden_slot): 1 both, `name` the name
        # alone (the extension and the type kept), 0 nothing; unset is 1.
        # `message` says which (sealing uploadHide).
        set hide [string tolower $opts(-hide)]
        if {$hide eq ""} {
            set hide 1
        } elseif {$hide ne "name"} {
            set hide [expr {[string is true -strict $hide] ? 1 : 0}]
        }
        $transfers set $id hide $hide

        if {![file isfile $path] || ![file readable $path]} {
            $transfers Terminal $id failed "file not readable"
            return
        }
        # Nothing to share: a host that lost the bytes on the way (an empty
        # file handed over by its bridge) learns it here, not from the peer.
        if {[file size $path] == 0} {
            $transfers Terminal $id failed "file is empty"
            return
        }
        # A plain file's slot asks for its own name and type: the url keeps
        # the filename (its extension drives a reader's kind detection), and
        # the server serves the type it was told. The name is the user's
        # (-name): a host keeps the bytes under a name of its own -- the app's
        # shell one of ASCII only. An encrypted file's slot names neither
        # (OnServiceForUpload, upload_hidden_slot) unless -hide says 0: its
        # name and type travel only inside the encrypted message.
        set name [attachment_file_name $opts(-name)]
        if {$name eq ""} { set name [file tail $path] }
        set mime [attachment_mime $name]
        # A file for a user or a room behind a gateway the account is
        # registered with goes to that gateway's own upload service when
        # it has one (GatewayService), in the clear: it is the recipient's
        # side already, and nothing of it is stored on our server. The
        # account's own service otherwise, and when the gateway gives no
        # slot. Asked first, the file encrypted only once the answer is
        # known.
        if {[$facade AtGateway $opts(-peer)]} {
            $transfers set $id total [file size $path]
            $transfers set $id encrypt 0
            $transfers set $id phase xmpp
            $transfers Watch $id
            $transfers EmitUpdate $id
            set serial [$transfers get $id serial]
            $facade GatewayService $opts(-peer) [mymethod OnGatewayForUpload $id $serial \
                $path $name $mime $opts(-encrypt)]
            return
        }
        $self UploadOwn $id $path $name $mime $opts(-encrypt)
    }

    # Upload $id to the account's own service: discovery, the service's
    # limit against the size that goes up (AES-GCM's 16-byte tag added
    # when $encrypt says), then the file encrypted, the slot and the PUT.
    # The limit before the encryption: a file for a gateway's chat skips
    # message's pre-check, and its way to this service (the gateway giving
    # no slot, a failed PUT) would otherwise encrypt a file of gigabytes to
    # a temp copy only for the limit to refuse it.
    method UploadOwn {id path name mime encrypt} {
        if {![file isfile $path] || ![file readable $path]} {
            $transfers Terminal $id failed "file not readable"
            return
        }
        set size [expr {[file size $path] + ($encrypt ? 16 : 0)}]
        $transfers set $id total $size
        $transfers set $id encrypt $encrypt
        # Discovery and the slot IQ under the same watch (paused while the
        # stream is down: OnInterrupted); the PUT re-arms it.
        $transfers set $id phase xmpp
        $transfers Watch $id
        $transfers EmitUpdate $id
        $facade DiscoverService [mymethod OnServiceForUpload $id \
            [$transfers get $id serial] $path $size $name $mime]
    }

    # The gateway's answer for upload $id: its service and limit, or ""
    # for none, then the account's own service.
    method OnGatewayForUpload {id serial path name mime encrypt service max} {
        if {![$transfers Current $id $serial]} return
        if {$service eq ""} {
            $self UploadOwn $id $path $name $mime $encrypt
            return
        }
        if {![file isfile $path] || ![file readable $path]} {
            $transfers Terminal $id failed "file not readable"
            return
        }
        set size [file size $path]
        if {$max > 0 && $size > $max} {
            $transfers Terminal $id failed "file exceeds gateway limit ($size > $max)"
            return
        }
        $transfers set $id gateway $service
        # What the account's own service takes if the PUT to the gateway
        # fails (GatewayPutFailed): the file as the caller asked for it.
        $transfers set $id gwfallback [list $path $name $mime $encrypt]
        $facade RequestSlot $service $name $size $mime \
            [mymethod OnGatewaySlot $id $serial $path $name $mime $encrypt $service]
    }

    # A gateway that gives no slot (it refused, or its answer was no
    # https slot) sends the file to the account's own service instead, as
    # if the gateway had none. Its <file-too-large/> is the end (R1-24 of
    # the gateway review): the recipient's network takes no file that
    # big, and one sent through our own service would only bounce when the
    # gateway fetched it.
    method OnGatewaySlot {id serial path name mime encrypt service slot} {
        if {![$transfers Current $id $serial]} return
        lassign $slot putUrl getUrl headers why
        set tooLarge [$facade GatewayTooLarge $why [$transfers get $id total]]
        if {$tooLarge ne ""} {
            $transfers Terminal $id failed $tooLarge
            return
        }
        if {$putUrl eq "" || $getUrl eq ""} {
            jlog inform "upload $id: $service at its gateway gave no slot ([if {$why ne ""} {string cat $why} else {string cat none}]); the account's own service instead"
            $transfers drop $id gateway
            $self UploadOwn $id $path $name $mime $encrypt
            return
        }
        if {[$transfers Transfer cget -backend] eq "builtin"} {
            # Ours to dial: public-only unless the host is our server's.
            $transfers set $id public [$facade GatewayPutPublic $putUrl]
        } elseif {![$facade GatewayPutHostOk $service $putUrl]} {
            jlog inform "upload $id: $service at its gateway gave a slot on [log_url $putUrl], a host of neither; the account's own service instead"
            $transfers drop $id gateway
            $transfers drop $id gwfallback
            $self UploadOwn $id $path $name $mime $encrypt
            return
        }
        $self OnSlotForUpload $id $serial $path $mime $slot
    }

    # The size check against the service's max-file-size is the quota,
    # checked here before any slot is asked: a file over it fails at once
    # with the two numbers, nothing sent.
    method OnServiceForUpload {id serial path size name mime serviceJid} {
        if {![$transfers Current $id $serial]} return
        set max [dict get [$facade services] upload_max]
        if {$serviceJid eq ""} {
            set why [$facade probeError]
            $transfers Terminal $id failed [expr {$why ne ""
                ? "upload service discovery failed: $why"
                : "no upload service advertised by server"}]
            return
        }
        if {$max > 0 && $size > $max} {
            $transfers Terminal $id failed "file exceeds server limit ($size > $max)"
            return
        }
        set putPath $path
        if {[$transfers get $id encrypt]} {
            if {[catch {$facade EncryptToTemp $path} enc]} {
                $transfers Terminal $id failed "encrypt: $enc"
                return
            }
            lassign $enc putPath key iv
            $transfers set $id tmpfile $putPath
            $transfers set $id mediakey $key
            $transfers set $id mediaiv  $iv
            set size [file size $putPath]
            $transfers set $id total $size
            # The watch armed before discovery ran on under the
            # encryption, which can take longer than its time (the TG5B
            # review of 1.2.14, L1): the slot IQ gets a fresh one.
            $transfers Watch $id
        }
        # The slot of an encrypted file names neither its name nor its
        # type (-hide 1): the server, and anyone who sees the
        # url, learns only that some file of this size went up; with -hide
        # `name` its kind too (the extension and the type).
        set hide [$transfers getor $id hide 1]
        if {[$transfers get $id encrypt] && $hide ne "0"} {
            lassign [upload_hidden_slot $hide $name $mime] name mime
        }
        $transfers set $id slotfor [list $serviceJid $name $size $mime $putPath]
        $facade RequestSlot $serviceJid $name $size $mime \
            [mymethod OnSlotForUpload $id $serial $putPath $mime]
    }

    # A PUT answered 403 for a slot whose url had to escape the file's name (a
    # space, letters outside ASCII): MongooseIM (to 6.13.0) signs the name
    # escaped twice, so its S3 store refuses every such PUT, a photo named in
    # Cyrillic or "Screenshot 1.png" alike. One more slot is asked for, under
    # a name that needs no escaping, the extension kept; what the message
    # says of the file keeps its real name. 1 when that slot was asked for.
    method PlainNamePut {id why} {
        if {![$transfers has $id slotfor] || [$transfers get $id abortstate] ne ""} { return 0 }
        lassign [$transfers get $id slotfor] serviceJid name size mime path
        if {![regexp {[^A-Za-z0-9._~-]} $name] || ![file isfile $path] || ![file readable $path]} { return 0 }
        jlog inform "upload $id: the PUT was refused ([log_redact $why]); once more under a name the url need not escape"
        $transfers drop $id slotfor
        $transfers drop $id puturl
        set tok [$transfers get $id httptoken]
        $transfers set $id httptoken ""
        if {$tok ne ""} { catch {$transfers Transfer forget $tok} }
        $transfers set $id lastfrac -1
        $transfers Watch $id
        $facade RequestSlot $serviceJid [lindex [upload_hidden_slot name $name $mime] 0] $size $mime \
            [mymethod OnSlotForUpload $id [$transfers get $id serial] $path $mime]
        return 1
    }

    # `-personal` of `upload` and `slot` (the personal storage, removed in
    # 1.3.0): taken out of the options array $arrName and ignored, a host
    # still passing it told once per call in the log. Gone next release.
    method DropPersonal {verb arrName} {
        upvar 1 $arrName opts
        if {![info exists opts(-personal)]} return
        if {[string is true -strict $opts(-personal)]} {
            jlog inform "file $verb: -personal is gone since 1.3.0 (no personal storage); ignored, the file goes to the upload service"
        }
        unset opts(-personal)
    }

    method OnSlotForUpload {id serial path mime slot} {
        if {![$transfers Current $id $serial]} return
        lassign $slot putUrl getUrl headers why
        if {$putUrl eq "" || $getUrl eq ""} {
            $transfers Terminal $id failed [if {$why ne ""} {string cat $why} else {string cat "server returned no slot"}]
            return
        }
        # The bytes to PUT are still there: a staged ciphertext lives in
        # the cache dir, which the platform may clear while the slot was
        # asked for. One lost is staged again from the file while that is
        # readable (the same size: AES-GCM adds its tag whatever the key),
        # and neither there is the plain "file not readable", never a path.
        if {![file isfile $path] || ![file readable $path]} {
            set path [$self Restage $id]
            if {$path eq ""} return
        }
        # The upload's same-origin redirect rule (ROBOTS.md, as http.tcl's
        # host-made uploads have it): the PUT carries the file, and a slot
        # service redirecting it to another origin would hand a plain share
        # to a host the user never chose.
        $transfers set $id puturl $putUrl
        $transfers set $id phase put
        if {[catch {
            $transfers Watch $id
            set tok [$transfers Transfer request -method PUT -url $putUrl -file $path \
                -type $mime -headers $headers -timeout $::tacky_file::BACKSTOP_MS \
                -progress [mymethod PutProgress $id $serial] \
                -redirect-allowed [list tacky_http_same_origin $putUrl] \
                -public [$transfers getor $id public 0] \
                -sealed [$transfers getor $id sealed 0] \
                -command [mymethod OnPutDone $id $serial $getUrl]]
            $transfers set $id httptoken $tok
        } err]} {
            if {[$self GatewayPutFailed $id "PUT: $err"]} return
            $transfers Terminal $id failed "PUT: $err"
        }
    }

    # A PUT to a gateway's slot that failed (a front before the gateway
    # that takes no body that big, or
    # the gateway down) is tried once more through the account's own
    # service, under the rule that service has for the chat: encrypted
    # as the caller's -encrypt says (an OMEMO chat),
    # never the gateway's plain exception. 1 when that upload started.
    #
    # Not for a transfer being ended: a
    # cancel's or a shutdown's Abort cancels the PUT, whose completion
    # comes here inside Abort, which ends the transfer right after; the
    # stall Abort takes this way itself, before anything is ended.
    method GatewayPutFailed {id why} {
        if {![$transfers has $id gwfallback]} { return 0 }
        if {[$transfers get $id abortstate] ne ""} { return 0 }
        lassign [$transfers get $id gwfallback] path name mime encrypt
        jlog inform "upload $id: the PUT to [$transfers get $id gateway] at its gateway failed ([log_redact $why]); the account's own service instead"
        $transfers drop $id gwfallback
        $transfers drop $id gateway
        $transfers drop $id puturl
        $transfers drop $id public
        set tok [$transfers get $id httptoken]
        $transfers set $id httptoken ""
        if {$tok ne ""} { catch {$transfers Transfer forget $tok} }
        $transfers set $id lastfrac -1
        if {![file isfile $path] || ![file readable $path]} {
            $transfers Terminal $id failed "file not readable"
            return 1
        }
        $self UploadOwn $id $path $name $mime $encrypt
        return 1
    }

    # The staged ciphertext of upload $id made again from its file, its new
    # key and iv recorded: the path, or "" when the file is gone too, the
    # transfer then failed "file not readable".
    method Restage {id} {
        set t [$transfers get $id]
        set src [dict get $t localpath]
        if {![dict getdef $t encrypt 0] || ![file isfile $src] || ![file readable $src]} {
            $transfers Terminal $id failed "file not readable"
            return ""
        }
        if {[catch {$facade EncryptToTemp $src} enc]} {
            $transfers Terminal $id failed "encrypt: $enc"
            return ""
        }
        lassign $enc tmp key iv
        jlog inform "upload $id: the staged copy was gone, staged again"
        $transfers set $id tmpfile $tmp
        $transfers set $id mediakey $key
        $transfers set $id mediaiv $iv
        return $tmp
    }

    method PutProgress {id serial token current total} {
        if {![$transfers Current $id $serial]} return
        $transfers ProgressCb $id $token $current $total
    }

    method OnPutDone {id serial getUrl token result} {
        set st [dict get $result status]
        set nc [dict get $result code]
        if {![$transfers Current $id $serial]} return
        # The host backend cannot be told the redirect rule; the URL that
        # answered is its backstop: a PUT that ended on another origin did
        # not fill the slot it was given.
        set answered [dict getdef $result url ""]
        if {$answered ne "" && ![tacky_http_same_origin $answered [$transfers getor $id puturl $answered]]} {
            $transfers Terminal $id failed "PUT redirected to another origin"
            return
        }
        if {$st eq "ok" && $nc >= 200 && $nc < 300} {
            set key [$transfers get $id mediakey]
            if {$key ne ""} {
                set getUrl [aesgcm_url $getUrl \
                    [$transfers get $id mediaiv] $key]
            }
            $transfers set $id url $getUrl
            $transfers Terminal $id done
        } else {
            set why "PUT status=$st code=$nc"
            if {[dict exists $result error]} { append why " ([dict get $result error])" }
            if {$st eq "ok" && $nc == 403 && [$self PlainNamePut $id $why]} return
            if {[$self GatewayPutFailed $id $why]} return
            $transfers Terminal $id failed $why
        }
    }
}
namespace eval ::tacky_file_uploads { namespace path [list ::tacky_file {*}[namespace path]] }
