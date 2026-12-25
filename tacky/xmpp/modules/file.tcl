# XEP-0300's other hash functions (tacky::crypto::digest); a build without the
# extension computes sha-256 alone, through ::tacky::omemo::sha256.
catch {package require tacky::crypto}

# File transfers (XEP-0363 upload + download). Every transfer has an id and
# reports progress/completion through one event, both directions:
#
#   file <Update> -id ID -direction upload|download -state active|done|failed|idle|offered \
#       -loaded L -total T -url U -localpath P \
#       -encrypted 0|1 -error MSG -verified 0|1 \
#       -transport http|p2p|ibb -peer FULLJID -message TS
#
# -verified, on a download (or direct receive) that ended `done`: 1 when
# the bytes were checked -- a hash the sender gave that we compute matched
# them (a share's XEP-0300 hash, a direct offer's or checksum's), or an
# OMEMO or JET file's GCM tag held -- or they are our own file; 0 when they
# were kept with nothing to check them by (a plain share with no hash, or
# none we compute; a direct file whose sender gave none). A download that
# fails a check is never `done`: it fails, `hash mismatch`, `decrypt: ...`
# or `checksum mismatch`. `file describe` and `message media` report the
# same flag for a file on disk, and a direct file's row carries it.
#
# A direct transfer (JINGLE-FT.md; jinglefile.tcl drives it through the
# p2p* methods below) reports `-transport p2p` (the data channel) or `ibb`,
# the peer's full JID, and `-message`, the timestamp of the message row it
# belongs to (the sender's own row, or the row the offer made); an HTTP
# transfer reports `-transport http` and -message 0. `offered` is an
# incoming offer waiting for `file accept -id ID` or `file decline -id ID`;
# a declined one ends `failed` with -error `declined`. Its file is filed
# under a `p2p:<sha-256 hex>/<name>` url, which `download`, `describe`,
# `read`, `export`, `plain_copy` and `uncache` take like any other
# (it is never fetched: it names a cached copy or nothing).
#
# `idle` is the neutral end: nothing transferring, nothing on disk, a fetch
# will start it. That covers a declined autofetch, a size-capped abort and a
# cancel. -error is only ever set on `failed`.
#
# Upload id is the caller's (the message own_id), known before the GET URL
# exists. A download has two possible sources: -url is wire data, fetched or
# refused, and -path is one of our own files, served where it lies. Pass both
# and the file is used while it is there, the url once it is not. Transfers are
# keyed and coalesced by the url, or by the path when there is no url yet.
# Thumbnails are the host's: it decodes the plaintext bytes `read` hands it, a ciphertext-at-rest file's
# it decodes the plaintext bytes `read` hands it, a ciphertext-at-rest file's
# included, at whatever size its display needs.
#
# Downloaded originals live under the data dir; upload staging under the
# cache dir, since a purge can regenerate it.
#
# The bytes are moved outside Tacky (TRANSFER.md): the GET and the PUT go
# through the backend's transfer object (modules/transfer.tcl), which hands them
# through Tacky's own client, to the host program, or refuses,
# as the backend's -transfer says. Everything else -- which URL, when, the gates,
# the XEP-0454 key, decryption, the rows, progress -- stays here.
#
# An MTProto secret chat's file (mtproto.tcl) is `mtproto:<id>/<chat tag>/<name>`: the
# ciphertext stays on the gateway's network until the user opens it (never fetched
# automatically: -auto ends it idle, mtproto-lazy), then the gateway is asked
# for an https url of it on the account's own upload service, the bytes
# are fetched as any download's and AES-256-IGE opened in memory as they
# land, and the file is kept at rest as an OMEMO one is (KeepMtproto): on
# the fly (the default) sealed again under AES-256-GCM with a fresh key and
# iv of its own in attachment_key, so a locked store is an unreadable file;
# keeping decrypted, plaintext. Its url carries no key, so a plaintext one
# is sealed under a fresh key too (Seal), and the mode's sweeps take it as
# they take an aesgcm:// file. Nothing decrypted is written on the way, and
# a failure leaves nothing (the .part is the ciphertext, deleted).
#
# A remote download that stops short -- a stall (the watch), a cancel, a
# network error -- after an answer that named a validator (a strong ETag or
# a Last-Modified) keeps its .part (Partials, at most PARTIALS_MAX, all
# deleted with the module), and the next download of the url continues it
# with Range and If-Range (transfer.tcl -offset): the bytes, a ciphertext's
# as any, are resumed as bytes, and judged, decrypted and checked only once
# whole, exactly as a download in one go (OnDownloaded). A failure of that
# check, the size cap or a refused redirect leaves nothing, as before.
#
# XEP-0454 (OMEMO media): `upload -encrypt 1` AES-256-GCMs the file, PUTs the
# ciphertext, and returns an aesgcm:// URL carrying the key/iv in its fragment;
# `download` recognises that scheme and fetches the https:// form.
#
# At rest (MEDIA.md §0.2), two modes, chosen by the installation setting
# `keep_attachments_decrypted` (default 0; OnTheFly). *Decrypt on the fly*
# (the default): an OMEMO download is kept on disk exactly as downloaded,
# ciphertext, in every storage mode, and its {iv key} is recorded as module
# state `attachment_key` under the same hash AttachPath names the file
# with; the bytes are decrypted in memory, on demand, by `read`
# (whole-file, tag-verified once, kept in a small LRU) and never written
# out as plaintext for viewing -- a locked store is an unreadable key row
# is an unreadable file. Such a file reports -encrypted 1 with no
# -localpath. *Keep decrypted* (the setting at 1): an OMEMO download is
# decrypted to
# plaintext once, when it lands, and is a plain file from then on. A plain
# (non-OMEMO) download is plaintext on disk in either mode. In both the GCM
# tag is checked when the download lands, and a file whose tag fails, or
# whose plaintext does not hash to what its share advertised
# (ExpectHashes), is refused then rather than kept to fail later.
#
# When the setting flips, `OnSetting` sweeps this account's cached OMEMO
# files (Sweep): turned on, every file with a key row is decrypted in place
# and loses the row (Unseal); turned off, every plaintext one is sealed
# again. A straggler is fixed on its first access (Settle). A sealed file
# is the share's own ciphertext again: it is encrypted under the key and iv
# its aesgcm:// url carries, so two accounts holding the same file agree on
# it. The plaintext files a keep-decrypted spell left behind are sealed
# once per account when its client is built in the default mode
# (SealOnce, then the module-state flag `file sealed`, which a client built
# keeping decrypted clears so the next default start looks again).
#
# backend's `-decrypt-on-the-fly` option and the earlier installation setting
# `attachment_decrypt_on_the_fly` are ignored: the old setting's default
# was the opposite of this one's, so a stored value of it is not read.
#
# A download the client starts by itself (rendering an inline image) passes
# -auto 1 -from SENDER and is subject to the autofetch policy and size cap
# (AutofetchRefusal: a sender the policy admits, wherever the url is -- a
# stranger's file never comes by itself under the default `contacts`, not
# even from our own server, a contact is a mutual one (subscription
# both), a room's occupant counts as the contact the room shows behind
# the nick or the -occupant_id, and a sender
# the user trusts for auto-download counts as a contact (SenderTrusted) --
# and a host that is our own server's or allowed by
# attachment_autofetch_foreign); one the user asked for is never gated. Either gate ends the transfer `idle`.
#
# Public API:
#   $client file download [-url U] [-path P] [-command {cb $localPath}] \
#       [-auto 0|1] [-from JID] [-occupant_id ID]  ;# "" on failure, and for ciphertext
#   $client file read     -url U | -path P [-offset N] [-length N]  ;# the plaintext bytes
#   $client file describe [-url U] [-path P]   ;# what is on disk, no transfer:
#       -> {hash H downloaded 0|1 localpath P encrypted 0|1}
#   $client file export   -url U | -path P -to DEST [-command {cb ok}]
#   $client file plain_copy -url U | -path P [-command {cb $path}] ;# a scratch copy, for an external app
#   $client file upload   -id ID -path P | -data BYTES [-name N] [-encrypt 0|1] [-hide 0|1|name] [-peer CHAT] \
#       -command {cb $getUrl} [-onerror {cb $why}] ;# "" on failure, or $why with -onerror
#   $client file slot     -name N -size BYTES [-mime M] \
#       -command {cb $slotDict} [-onerror {cb $why}]
#   $client file services                                     ;# the upload service
#   $client file cancel   -id ID | -url U | -path P
#   $client file uncache  -url U | -path P
#   $client file set_thumbnail -url U | -path P -data BYTES [-mime M] \
#       [-width W -height H]          ;# keep a thumbnail the host drew (see below)
#   $client file get_thumbnail -url U | -path P  ;# -> {data mime width height}
#
# One slot service: the account's domain, then its disco items, are probed
# and the first that advertises XEP-0363 (and is no gateway) is the upload
# service, every file of the account's going there, the chat with oneself's
# too. Its max-file-size is the quota checked here, before any slot is
# asked. Until 1.3.0 a second service marked https://ns.another.im/storage/0
# was a personal storage with a `keep` command; no server offered it and it
# is gone: `-personal`, still accepted for one release, is ignored with a
# log line.
#
# A gateway's own upload service (since 1.2.11). `upload -peer CHAT` names
# the chat the file is for; when CHAT is a user or a room behind a gateway
# the account is registered with (AtGateway: its domain a roster item
# subscribed to) and CHAT's own bare JID lists XEP-0363 in its disco#info
# (GatewayService: the gateway's domain names an identity of category
# gateway, and it advertises uploads on its users' and rooms' JIDs, never
# on its domain; its max-file-size the limit), the slot is
# asked of that JID and the file goes up in the clear, -encrypt notwithstanding:
# the gateway is the recipient's side (it hands the bytes straight
# on to its network) and nothing of the file is stored on our server. A gateway
# that gives no slot sends the file to the account's own service, as
# -encrypt says. A gateway's slot is PUT public-only unless its host is
# the server's (GatewayPutPublic); through a transfer
# backend that cannot keep that, only a slot on the gateway's own domain,
# the one above it or the server's (GatewayPutHostOk). `message` passes -peer only for a chat with no encryption
# of its own (message UploadPeer).

# The read cache's byte bound (tacky_file ReadCachePut): 256 MiB, but 32 MiB
# in the wasm build, whose heap is capped (the browser client's 1 GiB) and
# whose tab an iPhone kills as a whole when page and worker together run past
# its budget.
proc read_cache_bytes {os} {
    expr {$os eq "Emscripten" ? 33554432 : 268435456}
}

tacky::type tacky_file {
    option -client -readonly yes

    typevariable NS         urn:xmpp:http:upload:0
    typevariable DISCO_ITEMS http://jabber.org/protocol/disco#items
    typevariable DISCO_INFO  http://jabber.org/protocol/disco#info
    # An HTTP transfer fails when nothing moves for TIMEOUT_MS: the watch
    # (Watch) is re-armed by every progress report, so a large file on a
    # slow link runs as long as it keeps moving. The transfer object's own
    # deadline, the whole exchange on every backend (TRANSFER.md), is only
    # the backstop behind it.
    typevariable TIMEOUT_MS 60000
    typevariable BACKSTOP_MS [expr {6 * 3600 * 1000}]
    typevariable PARTIALS_MAX 16
    # The most bytes `upload -data` takes (a host's bytes in memory).
    typevariable UPLOAD_DATA_MAX 67108864
    # A staged copy of a host's bytes (`upload -data`) left behind by a
    # process that died mid-upload is swept when the module starts
    # (SweepStaged): one older than STAGE_STALE_S, at most STAGE_SWEEP_MAX
    # files looked at a start.
    typevariable STAGE_STALE_S 21600
    typevariable STAGE_SWEEP_MAX 256
    typevariable AUTOFETCH_DEFAULT contacts
    typevariable AUTOFETCH_MAX_DEFAULT 5242880
    # The trusted senders (SenderTrusted): their old node (read once, for
    # the move into the sync store), the most entries, an occupant id's
    # and a nick's most characters.
    typevariable NS_SENDERS https://ns.another.im/autofetch-senders/0
    typevariable SENDERS_MAX 500
    typevariable SENDER_ATTR_MAX 128
    # The setting's text last parsed, and its entries (TrustedSenders).
    variable SendersRaw ""
    variable SendersList {}
    # The verified tier once its watch is set (SendersStore); 1 when this
    # device held a list before it was moved (a stamp); 1 while this
    # session's read of the old node is on its way (SendersSettled).
    variable SendersTier ""
    variable SendersHeld 0
    variable SendersMoving 0

    variable client
    variable ServiceJid  ""   ;# discovered upload component ("" = none/unknown)
    variable MaxFileSize 0    ;# bytes; 0 = unknown / no advertised limit
    variable Candidate   ""   ;# the transient service seen so far in a probe
    variable CandidateMax 0
    # Whether that service, and the one found, deletes an upload (NS_DELETE).
    variable CandidateDeletes 0
    variable Deletes 0
    typevariable NS_DELETE urn:xmpp:http:upload:delete:0
    variable Discovered  0    ;# whether discovery has been attempted this session
    variable ServiceWaiters {} ;# commands waiting on the probe in flight
    # The probe's generation: a drop starts a new one, so the answers to a
    # walk the drop cut off (iq.tcl keeps its requests across a drop) are
    # dropped instead of ending that walk with "no service" for the session.
    variable ProbeGen 0
    # Why the last probe got no answer ("" once one resolved): the words
    # of an upload failed for want of a service.
    variable ProbeError ""
    variable Transfers        ;# array: id -> transfer dict
    variable DownloadByUrl    ;# array: url -> id (active downloads, for coalescing)
    variable Counter 0
    variable Serial 0         ;# every transfer's own number (Current)
    # The .part files of downloads that stopped short (a stall, a network
    # error, a cancel) and may be resumed: .part path -> {size N validator V
    # fetchurl U at MS} (KeepPartial, StartFetch). At most PARTIALS_MAX, the
    # oldest deleted; all of them deleted with the module.
    variable Partials -array {}
    variable ReadCache        ;# array: hash -> plaintext bytes (`read`, MEDIA.md §2)
    variable ReadOrder {}     ;# hashes, least recently read first
    variable ReadBytes 0
    # Smaller in a browser (read_cache_bytes): there the cache is wasm heap,
    # which on an iPhone shares one tab's memory budget with the page.
    # (Set by the typeconstructor: a typevariable's value is read in snit's
    # compiler, which has none of this file's procs.)
    typevariable FILE_READ_CACHE_BYTES 268435456
    typeconstructor {
        set FILE_READ_CACHE_BYTES [read_cache_bytes $::tcl_platform(os)]
    }
    typevariable FILE_READ_CACHE_COUNT 32
    variable ThumbMeta        ;# array: hash -> {size stamp}, the thumbnails kept
    variable ThumbLoaded 0
    variable ThumbBytes 0
    typevariable FILE_THUMB_CACHE_BYTES 67108864
    typevariable FILE_THUMB_MAX_BYTES 262144
    typevariable FILE_THUMB_REFRESH 86400

    constructor args {
        $self configurelist $args
        set client $options(-client)
        array set Transfers {}
        array set DownloadByUrl {}
        array set ReadCache {}
        array set ThumbMeta {}
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $self SweepStaged
        # An upload still asking for its slot waits out an interruption on
        # the IQ's own clocks, not on the stall watch (OnInterrupted).
        $client bus subscribe $self <Interrupted> [mymethod OnInterrupted]
        $client bus subscribe $self <Ready> [mymethod OnStreamBack]
        $client bus subscribe $self <Resumed> [mymethod OnStreamBack]
        $client bus subscribe $self <Closing> [mymethod OnClosing]
        # XEP-0447, whose shares message.tcl sends and reads (with XEP-0446
        # metadata, sources attached later, XEP-0448 encryption).
        $client caps addFeature urn:xmpp:sfs:0
        # XEP-0264 thumbnails: the bytes ride as XEP-0231 (modules/bob.tcl,
        # loaded before this module), a cid not inlined fetched through it.
        $client caps addFeature urn:xmpp:thumbs:1
        # XEP-0300 §5: the hashes namespace and one feature per function
        # this build can check.
        $client caps addFeature urn:xmpp:hashes:2
        foreach algo [hash_algos] {
            $client caps addFeature urn:xmpp:hash-function-text-names:$algo
        }
        # The trusted senders, kept in step with the account's other
        # devices through the sync store's verified tier; until this
        # device moved them there, the old node kept read-only for the
        # move (SendersSettled). The store is installed after this module:
        # its watch is set at <Ready>, before the store's own read.
        $client bus subscribe $self <Ready> [mymethod SendersOnReady]
        $client bus subscribe $self sync:<Settled> [mymethod SendersSettled]
        $self SendersLegacy
        # Plaintext OMEMO files from a keep-decrypted spell, sealed once.
        if {[catch {$self SealOnce} err]} {
            jlog inform "attachment seal: [log_redact $err]"
        }
    }

    destructor {
        catch {$self SweepCancel}
        catch {$client bus unsubscribe $self}
        foreach id [array names Transfers] {
            catch {tacky::clock after cancel [dict get $Transfers($id) timer]}
            catch {$self Transfer forget [dict get $Transfers($id) httptoken]}
        }
        if {$ScratchDir ne ""} {
            catch {file delete -force -- $ScratchDir}
            set Scratches [lsearch -all -inline -exact -not $Scratches $ScratchDir]
        }
        foreach part [array names Partials] { catch {file delete -- $part} }
        # The decrypted buffers go with the module: a `storage lock` destroys
        # the clients, so nothing decrypted outlives the key that opened it.
        $self ReadCacheClear
    }

    # A reconnect may land on a different server, so forget the discovered
    # service and re-probe lazily on the next upload. The probe the drop cut
    # off is dropped with its generation; the uploads that were waiting on
    # it ask again at once, the new probe held by the IQ module until there
    # is a session to send it on (and answered by its offline deadline if
    # none comes); else their uploads would sit `active` until the stall
    # watch failed them.
    method OnDisconnect {args} {
        set ServiceJid ""
        set MaxFileSize 0
        set Candidate ""
        set CandidateMax 0
        set Deletes 0
        set Discovered 0
        set waiters $ServiceWaiters
        set ServiceWaiters {}
        incr ProbeGen
        $self OnInterrupted
        foreach cmd $waiters { $self DiscoverService $cmd }
    }

    # The stream is down and the session is bringing it back (or none is
    # coming): an upload not yet at its PUT waits on an IQ, which the IQ
    # module holds across the drop on its offline deadline and SM replays,
    # so its stall watch stops until the stream is back (OnStreamBack). A
    # reconnect that takes longer than the watch would otherwise fail an
    # upload whose slot answer is on its way. A PUT is HTTP, independent of the stream,
    # and keeps its watch: it is still moving or it is not.
    method OnInterrupted {args} {
        foreach id [array names Transfers] {
            if {[dict getdef $Transfers($id) phase ""] eq "xmpp"} {
                catch {tacky::clock after cancel [dict get $Transfers($id) timer]}
                dict set Transfers($id) timer ""
            }
        }
    }

    method OnStreamBack {args} {
        foreach id [array names Transfers] {
            if {[dict getdef $Transfers($id) phase ""] eq "xmpp"
                    && [dict get $Transfers($id) timer] eq ""} {
                $self Watch $id
            }
        }
    }

    # Whether a stream is up to answer an IQ now; 1 when the IQ module
    # cannot say (a test's stand-in).
    method StreamLive {} {
        if {[catch {$client iq IsLive} live]} { return 1 }
        return $live
    }

    # The client is going (tacky_client shutdown): every transfer ends
    # failed with the reason, its request cancelled, its timer and temp
    # file gone, while the modules waiting on it (message, for an upload's
    # row) are still there to hear it; a probe's waiters go the same way.
    method OnClosing {args} {
        set reason [dict get $args -reason]
        set ServiceWaiters {}
        foreach id [array names Transfers] {
            if {[info exists Transfers($id)]} {
                $self Abort $id failed $reason
            }
        }
    }

    # --- Transfer registry ----------------------------------------------

    # The backend's transfer object, the one HTTP door (modules/transfer.tcl).
    # A request names this account, for the certificates its user accepted
    # (CERTPIN, transfer.tcl's -acc).
    method Transfer {args} {
        if {[lindex $args 0] eq "request"} {
            lappend args -acc [jid bare [$client cget -jid]]
        }
        [$client cget -owner] transfer {*}$args
    }

    # A caller's id (an upload's row) that is still live is refused: taking
    # it over would hand the first transfer's stall timer and completions to
    # the second, so the wrong file would get the url or the failure. The
    # first one finishes and reports as it would have.
    method NewTransfer {direction url {id ""} {maxbytes 0}} {
        if {$id eq ""} {
            set id [incr Counter]
        } elseif {[info exists Transfers($id)]} {
            return -code error -errorcode {TACKY FILE BUSY} \
                "transfer $id is already in progress"
        }
        set Transfers($id) [dict create \
            direction $direction state active loaded 0 total 0 \
            url $url localpath "" encrypted 0 error "" \
            cmds {} done 0 lastfrac -1 timer "" httptoken "" \
            mediakey "" mediaiv "" tmpfile "" maxbytes $maxbytes \
            abortstate "" abortreason "" \
            transport http peer "" message 0 sid "" cancelcb "" auto 0 \
            verified 0 from "" serial [incr Serial] phase "" sealed 0]
        return $id
    }

    # Whether a callback made for transfer $id's attempt $serial is still
    # that attempt's: the id is the caller's (an upload's row), so a cancel
    # and a Retry make a new transfer under the same id, and the slot answer
    # or the PUT's end of the cancelled one must not be taken for the new
    # one's: an answer held across a reconnect would reach the Retry's
    # transfer and PUT the cancelled one's ciphertext, deleted with it.
    method Current {id serial} {
        return [expr {[info exists Transfers($id)]
            && [dict get $Transfers($id) serial] == $serial}]
    }

    # The transfers not over yet, uploads and downloads: what `storage
    # close_main` waits for (tacky_type MainTierBusy), since closing the
    # main tier destroys this client and every transfer with it.
    method live_count {} {
        return [array size Transfers]
    }

    # Test seam: a field of a live transfer (the suite lands a download
    # through OnDownloaded without a network).
    method SetTransfer {id key value} { dict set Transfers($id) $key $value }

    method EmitUpdate {id} {
        set t $Transfers($id)
        $client emit file <Update> -id $id \
            -direction [dict get $t direction] -state [dict get $t state] \
            -loaded [dict get $t loaded] -total [dict get $t total] \
            -url [dict get $t url] -localpath [dict get $t localpath] \
            -encrypted [dict get $t encrypted] \
            -error [dict get $t error] -verified [dict get $t verified] \
            -transport [dict get $t transport] -peer [dict get $t peer] \
            -message [dict get $t message] -message_id [dict getdef $t message_id ""]
    }

    # Throttled to whole-percent steps so large transfers don't flood the bus.
    method ProgressCb {id token current total} {
        if {![info exists Transfers($id)]} return
        $self Watch $id
        if {[$self OverMaxBytes $id $total $current]} {
            $self Abort $id idle autofetch-too-large
            return
        }
        dict set Transfers($id) loaded $current
        dict set Transfers($id) total $total
        set frac [expr {$total > 0 ? double($current) / $total : 0.0}]
        if {$frac - [dict get $Transfers($id) lastfrac] < 0.01 && $frac < 1.0} {
            return
        }
        dict set Transfers($id) lastfrac $frac
        $self EmitUpdate $id
    }

    # (Re)arm the stall watch of a transfer: TIMEOUT_MS from now with no
    # progress ends it failed/timeout through Abort, which also stops the
    # exchange still running.
    method Watch {id} {
        catch {tacky::clock after cancel [dict get $Transfers($id) timer]}
        dict set Transfers($id) timer ""
        # A direct transfer's clocks are its session's (jinglefile.tcl: every
        # phase has one). As long as the session's stall timer, this one
        # ended the session a moment after it had gone on to the next
        # transport.
        if {[dict get $Transfers($id) sid] ne ""} return
        # Waiting on an IQ with no stream to answer it: the IQ's offline
        # deadline bounds it, and the watch starts when the stream is back.
        if {[dict get $Transfers($id) phase] eq "xmpp" && ![$self StreamLive]} return
        dict set Transfers($id) timer \
            [tacky::clock after $TIMEOUT_MS [mymethod Abort $id failed timeout]]
    }

    # total is Content-Length; current catches a server that understated it.
    method OverMaxBytes {id total current} {
        set max [dict get $Transfers($id) maxbytes]
        if {$max <= 0} { return 0 }
        return [expr {$total > $max || $current > $max}]
    }

    # The transfer's cancel runs its completion callback with error/cancelled
    # (OnDownloaded or OnPutDone, which end in Terminal), so the state and
    # reason are recorded first: Terminal reports these rather than its
    # caller's, in that order or should a completion have been queued
    # already. The Terminal below is then a no-op, or the only report for a
    # transfer that never reached the wire.
    #
    # A PUT to a gateway's slot that stalls (the watch's timeout) is a
    # failed PUT like any other: it goes to
    # the account's own service once (GatewayPutFailed, which drops the
    # stalled request without its completion), and the transfer lives on.
    method Abort {id state reason} {
        if {![info exists Transfers($id)]} return
        set t $Transfers($id)
        if {$state eq "failed" && $reason eq "timeout" && [dict get $t phase] eq "put"
                && [dict exists $t gwfallback] && [dict get $t abortstate] eq ""} {
            dict set Transfers($id) timer ""
            if {[$self GatewayPutFailed $id "PUT: stalled"]} return
        }
        dict set Transfers($id) abortstate $state
        dict set Transfers($id) abortreason $reason
        if {[dict get $t httptoken] ne ""} {
            catch {$self Transfer cancel [dict get $t httptoken]}
        }
        # A direct transfer's session is told first, so its terminate goes
        # out before the host sees the end (the hook ends in Terminal too,
        # which the `done` flag makes a no-op the second time).
        if {[dict get $t cancelcb] ne ""} {
            dict set Transfers($id) cancelcb ""
            catch {{*}[dict get $t cancelcb]}
        }
        $self Terminal $id $state $reason
    }

    # A caller waiting on a transfer: its -command, and its -onerror ("" for
    # an upload, and for our own callers, which hear "" on a failure).
    method AddWaiter {id command onerror} {
        if {$command eq "" && $onerror eq ""} return
        dict lappend Transfers($id) cmds [list $command $onerror]
    }

    # Single terminal point for both directions: set state, emit, answer
    # each waiter, then drop the registry entry. done: -command hears the
    # result (getUrl for upload; for a download the local path when there
    # is a plaintext one, "" for a ciphertext file, which a host reads with
    # `read`). failed: -onerror hears the reason, cancelled (idle by
    # `cancel`): -onerror hears `cancelled`; a waiter with no -onerror hears
    # "" on its -command, as does every waiter of a transfer held back
    # (idle by the autofetch policy or its size cap).
    # The reason is diagnostic; only a failure puts it on the event.
    method Terminal {id state {reason ""}} {
        if {![info exists Transfers($id)]} return
        if {[dict get $Transfers($id) done]} return
        if {[dict get $Transfers($id) abortstate] ne ""} {
            set state [dict get $Transfers($id) abortstate]
            set reason [dict get $Transfers($id) abortreason]
        }
        dict set Transfers($id) done 1
        dict set Transfers($id) state $state
        dict set Transfers($id) error [if {$state eq "failed"} {string cat $reason}]
        set t $Transfers($id)
        catch {tacky::clock after cancel [dict get $t timer]}
        if {[dict get $t tmpfile] ne ""
                && !($state ne "done" && [$self KeepPartial $t])} {
            catch {file delete -- [dict get $t tmpfile]}
        }
        if {[dict getdef $t stagefile ""] ne ""} {
            catch {file delete -- [dict get $t stagefile]}
        }
        if {$reason ne "" && $state in {failed idle}} {
            jlog inform "file transfer $state: [log_redact $reason]"
        }
        $self EmitUpdate $id
        set res ""
        set err ""
        if {$state eq "done"} {
            set res [if {[dict get $t direction] eq "upload"} {
                dict get $t url
            } else {
                dict get $t localpath
            }]
        } elseif {$state eq "failed"} {
            set err [if {$reason ne ""} {string cat $reason} else {string cat "transfer failed"}]
        } elseif {$reason eq "cancelled"} {
            set err cancelled
        }
        # The entry goes before the callbacks run: one of them may start the
        # next transfer under this id (an album's next file, message.tcl
        # AlbumNext) or download this url again, and that one must neither
        # be deleted here nor join this finished one. A callback's error is
        # logged, and the others still run.
        if {[dict get $t direction] eq "download"
                && [info exists DownloadByUrl([dict get $t url])]
                && $DownloadByUrl([dict get $t url]) eq $id} {
            unset DownloadByUrl([dict get $t url])
        }
        unset Transfers($id)
        foreach w [dict get $t cmds] {
            lassign $w command onerror
            if {$err ne "" && $onerror ne ""} {
                set c [list {*}$onerror $err]
            } elseif {$command ne ""} {
                set c [list {*}$command $res]
            } else {
                continue
            }
            if {[catch {{*}$c} cerr]} {
                jlog error "file transfer $id: a completion callback failed: $cerr"
            }
        }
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
        if {[array size Partials] >= $PARTIALS_MAX} {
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

    method cancel {args} {
        array set opts {-id "" -url "" -path ""}
        array set opts $args
        set id $opts(-id)
        set srcKey [$self SourceKey $opts(-url) $opts(-path)]
        if {$id eq "" && $srcKey ne "" \
                && [info exists DownloadByUrl($srcKey)]} {
            set id $DownloadByUrl($srcKey)
        }
        if {$id eq ""} return
        if {![info exists Transfers($id)]} {
            # An upload that waits for its room to say whether it is
            # encrypted is no transfer yet (message.tcl LobbyDefer).
            if {[$client has message]} { $client message LobbyCancel $id }
            return
        }
        $self Abort $id idle cancelled
    }

    # --- Direct transfers (JINGLE-FT.md; driven by jinglefile.tcl) ---------

    # A direct transfer's registry entry, under the caller's id (the row
    # timestamp of a send) or a fresh one (an offer). -message is the row
    # the host keys it by, at its stamp in -chat, whose id (Message.id) the
    # events carry as well. -state is the first state the host is told
    # (`offered` for an incoming offer).
    method p2p_open {args} {
        array set opts {-id "" -direction download -transport p2p -peer "" \
            -total 0 -path "" -sid "" -message 0 -chat "" -state active}
        array set opts $args
        set id [$self NewTransfer $opts(-direction) "" $opts(-id)]
        dict set Transfers($id) state $opts(-state)
        dict set Transfers($id) total $opts(-total)
        dict set Transfers($id) transport $opts(-transport)
        dict set Transfers($id) peer $opts(-peer)
        dict set Transfers($id) message $opts(-message)
        dict set Transfers($id) message_id [if {$opts(-chat) ne ""} {
            $client message messagestore idAt $opts(-chat) $opts(-message)
        }]
        dict set Transfers($id) sid $opts(-sid)
        dict set Transfers($id) localpath $opts(-path)
        dict set Transfers($id) cancelcb [list $client jinglefile cancel -sid $opts(-sid)]
        $self EmitUpdate $id
        return $id
    }

    method p2pProgress {id loaded} {
        if {![info exists Transfers($id)]} return
        $self ProgressCb $id "" $loaded [dict get $Transfers($id) total]
    }

    method p2pState {id state} {
        if {![info exists Transfers($id)]} return
        dict set Transfers($id) state $state
        $self EmitUpdate $id
    }

    method p2pTransport {id transport} {
        if {![info exists Transfers($id)]} return
        dict set Transfers($id) transport $transport
        $self EmitUpdate $id
    }

    method p2pDone {id url} {
        if {![info exists Transfers($id)]} return
        dict set Transfers($id) url $url
        dict set Transfers($id) cancelcb ""
        $self Terminal $id done
    }

    method p2pFail {id reason} {
        if {![info exists Transfers($id)]} return
        dict set Transfers($id) cancelcb ""
        $self Terminal $id failed $reason
    }

    # The received bytes go to rest: from the session's .part to the
    # attachments directory under their `p2p:` url, exactly as a download
    # of the same file would be kept (MEDIA.md §0.2). A JET transfer's
    # ciphertext stays so with its key row on the fly and is decrypted now
    # keeping decrypted; the url's hash is of the bytes
    # as stored. -verified is jinglefile's verdict (0: the sender gave no
    # hash), recorded for `describe`. Answers {url localpath encrypted}.
    method p2p_land {args} {
        array set opts {-id "" -part "" -name "" -key "" -iv "" -verified 1}
        array set opts $args
        set id $opts(-id)
        set part $opts(-part)
        set sealed 0
        if {$opts(-key) eq ""} {
            # A plain file is hashed in pieces, never read whole.
            set digest [hash_file_digest sha-256 $part]
        } else {
            # The GCM tag is checked now in either mode: a file whose tag
            # fails is refused here, never kept to fail each later `read`.
            # A piece at a time (media_decrypt_file), never the file whole.
            if {[$self OnTheFly]} {
                ::tacky::omemo::media_decrypt_file $opts(-key) $opts(-iv) $part
                set sealed 1
            } else {
                ::tacky::omemo::media_decrypt_file $opts(-key) $opts(-iv) $part $part.plain.part
                try {
                    file rename -force -- $part.plain.part $part
                } on error {err opts} {
                    catch {file delete -- $part.plain.part}
                    return -options $opts $err
                }
            }
            set digest [hash_file_digest sha-256 $part]
        }
        set url [p2p_url [binary encode base64 $digest] $opts(-name)]
        set hash [$self UrlHash $url]
        set full [$self AttachPath $url $hash]
        file mkdir [file dirname $full]
        file rename -force -- $part $full
        set out [dict create url $url localpath "" encrypted 0]
        if {$sealed} {
            $self StoreAttachKey $hash $opts(-iv) $opts(-key)
            dict set out encrypted 1
        } else {
            dict set out localpath $full
        }
        set verified [expr {$opts(-verified) ? 1 : 0}]
        $self RecordVerified $hash $verified
        if {[info exists Transfers($id)]} {
            dict set Transfers($id) verified $verified
            foreach k {url localpath encrypted} {
                dict set Transfers($id) $k [dict get $out $k]
            }
        }
        return $out
    }

    # accept -id ID | decline -id ID: an offer's answer (JINGLE-FT.md §3.3).
    tackymethod accept {args} {
        array set opts {-id ""}
        array set opts $args
        set id $opts(-id)
        if {$id eq "" || ![info exists Transfers($id)]} { error "no such transfer" }
        $client jinglefile accept -sid [dict get $Transfers($id) sid]
        return
    }

    tackymethod decline {args} {
        array set opts {-id ""}
        array set opts $args
        set id $opts(-id)
        if {$id eq "" || ![info exists Transfers($id)]} { error "no such transfer" }
        $client jinglefile decline -sid [dict get $Transfers($id) sid]
        return
    }

    # request_direct -chat CHAT -id ID: ask the device that offered a
    # row's file directly for it again (XEP-0234 §5), once its transfer
    # ended without the file; resumed from the bytes kept, when any
    # (jinglefile.tcl, Request). Answers the transfer's id: its progress
    # and end are `file <Update>` events like an offer's, -message TS.
    tackymethod request_direct {args} {
        set args [$client message RowArgs $args]
        array set opts {-chat "" -timestamp ""}
        array set opts $args
        if {$opts(-chat) eq "" || ![string is entier -strict $opts(-timestamp)]} {
            error "request_direct: -chat and -id are required"
        }
        set row [$client message messagestore rowAt $opts(-chat) $opts(-timestamp)]
        if {$row eq ""} { error "no such message" }
        set att [lindex [dict get $row attachments] 0]
        if {![dict getdef $att p2p 0] || [dict getdef $att url ""] ne ""} {
            error "not a direct offer still without its file"
        }
        return [$client jinglefile Request -chat $opts(-chat) -timestamp $opts(-timestamp)]
    }

    # --- Download ------------------------------------------------------

    # The autofetch settings are global: backend-level store, not the client's.
    method AutofetchMax {} {
        return [tacky_setting_get $client attachment_autofetch_max \
            $AUTOFETCH_MAX_DEFAULT]
    }

    # The policy `attachment_autofetch` as the gate reads it
    # (tacky_autofetch_policy): contacts (unset, the default), never, or
    # anyone; the older `everyone` and any unknown value are contacts.
    method AutofetchPolicy {} {
        return [tacky_autofetch_policy \
            [tacky_setting_get $client attachment_autofetch $AUTOFETCH_DEFAULT]]
    }

    # Defaults to "contacts": a fetch is an outbound request to a host the
    # sender chose, so under "anyone" a stranger's message reports our IP on
    # arrival. Callers exempt the user's own sends by omitting -auto. This is
    # the sender half of the gate (AutofetchRefusal), wherever the url is.
    # $occId is the message's occupant id in a room (the row's), "" elsewhere.
    method AutofetchAllowed {from {occId ""}} {
        switch -- [$self AutofetchPolicy] {
            never { return 0 }
            anyone { return 1 }
            default { return [$self AdmitsSender $from $occId] }
        }
    }

    # Whether the `contacts` policy admits $from (attachment_autofetch's and
    # attachment_autofetch_stickers', here and in http.tcl): a mutual
    # contact, ourselves or our own server's service (SenderIsContact), or
    # a sender the user trusts for auto-download (SenderTrusted): "treat
    # as a contact for auto-download", so it follows
    # the same policy -- `never` refuses them too.
    method AdmitsSender {from {occId ""}} {
        expr {[$self SenderIsContact $from 1 $occId] || [$self SenderTrusted $from $occId]}
    }

    # A sender with a subscription either way, or our own account (a file
    # another device of ours sent, a carbon); with $mutual a subscription
    # both ways only, as `attachment_autofetch` and
    # `attachment_autofetch_stickers` judge (AutofetchAllowed, http.tcl
    # AutofetchRefusal and StickerRefusal). In a room we know -- joined,
    # joining, subscribed or
    # bookmarked -- the sender is room/nick, and is judged by the real JID
    # behind it where the room shows one (muc SenderRealJid: by $occId, the
    # message's occupant id, learnt or here now, else the occupant here
    # under the nick), never by the nick: an occupant who is a contact
    # counts as that contact. A room's private message is the same
    # room/nick. An
    # occupant of an anonymous room, or one whose JID the room hid from us,
    # is no contact.
    # A service of our own server counts as a contact: a JID with no
    # localpart and no resource whose
    # domain is the account's or a subdomain of it (pubsub.example.org, the
    # sticker catalogue's service, and a pack sheet served from there);
    # another server's service is not, nor a user of ours who is no contact.
    method SenderIsContact {from {mutual 0} {occId ""}} {
        if {$from eq "" || ![jid valid $from]} { return 0 }
        if {[$self OwnService $from]} { return 1 }
        set subscribed [expr {$mutual ? {both} : {to from both}}]
        set bare [jid norm [jid bare $from]]
        set me [$client bare]
        if {$bare eq $me} { return 1 }
        if {[$self IsRoom $bare]} {
            set bare [$self RoomSenderJid $from $occId]
            if {$bare eq ""} { return 0 }
            if {$bare eq $me} { return 1 }
        }
        return [expr {[$client roster subscription -jid $bare] in $subscribed}]
    }

    # Whether $bare is a room we know: joined, joining, subscribed or
    # bookmarked (muc IsKnown, message IsKnownRoom).
    method IsRoom {bare} {
        set room 0
        catch {set room [$client muc IsKnown $bare]}
        if {!$room} { catch {set room [$client message IsKnownRoom $bare]} }
        return $room
    }

    # The real bare JID behind room/nick $from (muc SenderRealJid), "" when
    # the room shows none.
    method RoomSenderJid {from occId} {
        set real ""
        catch {
            set real [$client muc SenderRealJid [jid bare $from] [jid resource $from] $occId]
        }
        if {$real eq "" || ![jid valid $real]} { return "" }
        return [jid norm [jid bare $real]]
    }

    # -- trusted senders (since 1.3.0-beta6) ------------------------------
    #
    # The people whose files come by themselves as a contact's do, without
    # being on the roster: "treat as a contact for auto-download", so they follow
    # attachment_autofetch and attachment_autofetch_stickers exactly as a
    # contact does -- `never` refuses them too, the host and size rules
    # apply. This is per sender, not per server: there is no host list.
    #
    # An entry is the person's bare JID ({jid J}) wherever the JID is
    # known: a 1:1 stranger, or a room's occupant whose real JID the room
    # shows (muc SenderRealJid), who is then trusted in every room and in
    # a 1:1 chat alike. A room's occupant whose JID the room hides is kept
    # by the occupant id that room vouches for ({room R occupant_id O nick
    # N}, the nick for the list's reader only): trusted in that room alone,
    # under any nick, and not at all in a room that vouches for no ids
    # (refused; nothing there tells one person from the next holder of a
    # nick). A message judged by an entry of the second kind must carry
    # the occupant id (file download / http download -occupant_id).
    #
    # Kept in the account's settings (autofetch_senders, the entries;
    # autofetch_senders_ts, the stamp of the last change here) and, since
    # 1.4.0, synced to the account's other devices as one entry per
    # sender in the sync store's verified tier (docs/protocol/sync-0.md
    # section 7.4): key sender/<jid> with value {}, or
    # sender/<room>/<occupant-id> with {"nick":N}; a sender untrusted is a
    # tombstone. Entries signed by a device of ours the user has not
    # verified are not taken (sync.tcl), and each is checked as the old
    # list's elements were (SendersTake). A device without an OMEMO
    # identity keeps its list to itself (the store stays local).
    #
    # The old node, https://ns.another.im/autofetch-senders/0 (docs/
    # protocol/autofetch-senders-0.md), is read once per device for the
    # move (sync.tcl's header, sync-0.md section 7.5): at the verified
    # tier's first settled read, when this device had a list stamp or the
    # tier holds no moved/autofetch-senders; its newer list replaces the
    # one here whole as in 1.3.10, each sender is put at that list's
    # stamp, and whatever the store holds newer is taken. It is never
    # written, nor read again.

    # The entries, in the order trusted.
    method TrustedSenders {} {
        if {[catch {$client setting get -key autofetch_senders} raw]} { return {} }
        if {$raw ne $SendersRaw} {
            set SendersRaw $raw
            set SendersList [SendersParse $raw]
        }
        return $SendersList
    }

    # The list's stamp, 0 for none.
    method sendersTs {} {
        if {[catch {$client setting get -key autofetch_senders_ts} ts]
                || ![string is entier -strict $ts] || $ts < 0} {
            return 0
        }
        # One too far ahead (kept before 1.4.0 bounded stamps) is 1, saved.
        set h [::xmpp::client::pte_seal::healed $ts]
        if {$h != $ts} { catch {$client setting set -key autofetch_senders_ts -value $h} }
        return $h
    }

    # Whether the user trusts $from for auto-download: its bare JID listed;
    # in a room the real JID the room shows behind room/nick listed, or the
    # message's occupant id $occId listed for that room.
    method SenderTrusted {from {occId ""}} {
        if {$from eq "" || ![jid valid $from]} { return 0 }
        set list [$self TrustedSenders]
        if {![llength $list]} { return 0 }
        set bare [jid norm [jid bare $from]]
        if {[$self IsRoom $bare]} {
            set real [$self RoomSenderJid $from $occId]
            if {$real ne "" && [SendersFind $list [dict create jid $real]] >= 0} { return 1 }
            if {$occId eq ""} { return 0 }
            return [expr {[SendersFind $list [dict create room $bare occupant_id $occId]] >= 0}]
        }
        return [expr {[SendersFind $list [dict create jid $bare]] >= 0}]
    }

    # The entry -jid, or -room with -occupant_id (and -nick), names: the
    # real JID's entry where the room shows one for that id. An error for
    # arguments that name nobody, a room's own JID, or an occupant of a
    # room that vouches for no occupant ids.
    method SenderEntry {verb opts} {
        set jid [dict getdef $opts -jid ""]
        set room [dict getdef $opts -room ""]
        set occ [dict getdef $opts -occupant_id ""]
        if {$room ne "" || $occ ne ""} {
            if {$room eq "" || $occ eq "" || ![jid valid $room]} {
                error "file $verb: -room and -occupant_id go together"
            }
            set room [jid norm [jid bare $room]]
            if {[string length $occ] > $SENDER_ATTR_MAX} {
                error "file $verb: -occupant_id is too long"
            }
            set real ""
            catch {set real [$client muc SenderRealJid $room "" $occ]}
            if {$real ne "" && [jid valid $real]} {
                return [dict create jid [jid norm [jid bare $real]]]
            }
            if {$verb eq "trust_sender"
                    && ([catch {$client muc TrustsOccupantId $room} ok] || !$ok)} {
                error "file $verb: $room vouches for no occupant ids"
            }
            set nick [string range [dict getdef $opts -nick ""] 0 $SENDER_ATTR_MAX-1]
            return [dict create room $room occupant_id $occ nick $nick]
        }
        if {$jid eq "" || ![jid valid $jid]} { error "file $verb needs -jid, or -room and -occupant_id" }
        set bare [jid norm [jid bare $jid]]
        if {[$self IsRoom $bare] && [jid resource $jid] ne ""} {
            error "file $verb: $jid is a room's occupant; name them by -room and -occupant_id"
        }
        if {[$self IsRoom $bare]} { error "file $verb: $bare is a room" }
        return [dict create jid $bare]
    }

    tackymethod trusted_senders {args} {
        return [$self SendersView]
    }

    # The list as the wire has it (TrustedSender): every field, "" where
    # the entry has none.
    method SendersView {} {
        lmap e [$self TrustedSenders] {
            dict create jid [dict getdef $e jid ""] room [dict getdef $e room ""] \
                occupant_id [dict getdef $e occupant_id ""] nick [dict getdef $e nick ""]
        }
    }

    # trust_sender -jid J | -room R -occupant_id O ?-nick N?: the sender's
    # files come by themselves as a contact's do. The list.
    tackymethod trust_sender {args} {
        set entry [$self SenderEntry trust_sender $args]
        set list [$self TrustedSenders]
        set at [SendersFind $list $entry]
        if {$at >= 0} {
            # The same occupant under a newer nick: the name the list shows.
            if {[dict exists $entry room] && [dict get $entry nick] ne ""
                    && [dict get [lindex $list $at] nick] ne [dict get $entry nick]} {
                lset list $at $entry
                $self SendersChangedHere $list
            }
            return [$self SendersView]
        }
        if {[llength $list] >= $SENDERS_MAX} {
            error "file trust_sender: at most $SENDERS_MAX trusted senders"
        }
        lappend list $entry
        $self SendersChangedHere $list
        return [$self SendersView]
    }

    # untrust_sender -jid J | -room R -occupant_id O: no longer. For an
    # occupant whose real JID the room shows, that JID's entry and the
    # occupant id's both go. The list.
    tackymethod untrust_sender {args} {
        set entry [$self SenderEntry untrust_sender $args]
        set drop [list $entry]
        if {[dict exists $entry jid] && [dict exists $args -room]} {
            lappend drop [dict create room [jid norm [jid bare [dict get $args -room]]] \
                occupant_id [dict get $args -occupant_id]]
        }
        set list [$self TrustedSenders]
        set kept [lmap e $list {
            set gone 0
            foreach d $drop { if {[SendersSame $e $d]} { set gone 1 } }
            if {$gone} continue
            string cat $e
        }]
        if {[llength $kept] != [llength $list]} { $self SendersChangedHere $kept }
        return [$self SendersView]
    }

    # sender_admitted -from F ?-occupant_id O?: whether the `contacts`
    # policy admits F's files (AdmitsSender): a mutual contact, ourselves,
    # a service of our own server or a trusted sender, a room's occupant by
    # the real JID the room shows or by the message's occupant id.
    tackymethod sender_admitted {args} {
        set from [dict getdef $args -from ""]
        return [expr {[$self AdmitsSender $from [dict getdef $args -occupant_id ""]] ? 1 : 0}]
    }

    # A change made here: stamped past the clock and the list's stamp,
    # kept, told, and each sender it added, renamed or dropped put into
    # the sync store (SendersMirror).
    method SendersChangedHere {list} {
        set old [$self TrustedSenders]
        set now [tacky::clock microseconds]
        set ts [$self sendersTs]
        $self SetSenders $list [expr {$now > $ts ? $now : $ts + 1}]
        $self SendersMirror $old $list
    }

    method SetSenders {list ts} {
        $client setting set -key autofetch_senders -value $list
        $client setting set -key autofetch_senders_ts -value $ts
        $client emit file <TrustedSenders> -senders [$self SendersView]
    }

    # -- trusted senders in the sync store (since 1.4.0) -----------------

    # 1 once this device moved its list into the store (sync moved; read
    # from the setting, as the constructor runs before the store's).
    method SendersMoved {} {
        expr {![catch {$client setting get -key sync_moved:autofetch-senders} v] && $v eq "1"}
    }

    # The verified tier, its watch of sender/ set on first use.
    method SendersStore {} {
        if {$SendersTier eq ""} {
            set t [$client sync tier verified]
            $t watch sender/ [mymethod SendersFromStore]
            set SendersTier $t
        }
        return $SendersTier
    }

    # Until this device moved its list: whether it held one (a stamp),
    # and the old node declared read-only, read at SendersSettled's want.
    method SendersLegacy {} {
        if {[$self SendersMoved]} return
        set SendersHeld [expr {[$self sendersTs] > 0}]
        if {[catch {
            $client pte_seal sync autofetch-senders -node $NS_SENDERS -legacy 1 \
                -what "trusted senders" -list "a trusted senders list" -signer verified \
                -stamp [mymethod sendersTs] -apply [mymethod ApplySendersItem] \
                -settled [mymethod SendersMove]
        } err]} {
            jlog debug "file: trusted senders' old node not read: $err"
        }
    }

    method SendersOnReady {args} {
        set SendersMoving 0
        catch {$self SendersStore}
    }

    # The store's key and value of entry $e.
    proc SenderKey {e} {
        if {[dict exists $e jid]} { return sender/[dict get $e jid] }
        return sender/[dict get $e room]/[dict get $e occupant_id]
    }
    proc SenderValue {e} {
        if {[dict exists $e jid]} { return "{}" }
        ::tacky::core::json::object nick [::tacky::core::json::string [dict get $e nick]]
    }

    # The changes from list $old to list $new into the store: a sender
    # added or renamed put, one gone a tombstone. A refusal (TACKY SYNC
    # FULL) is logged; the list here stays as the user left it.
    method SendersMirror {old new} {
        if {[catch {$self SendersStore} t]} {
            jlog debug "file: trusted senders not synced: $t"
            return
        }
        set before {}
        foreach e $old { dict set before [SenderKey $e] [SenderValue $e] }
        set after {}
        foreach e $new { dict set after [SenderKey $e] [SenderValue $e] }
        dict for {key value} $after {
            if {[dict exists $before $key] && [dict get $before $key] eq $value} continue
            if {[catch {$t own_set $key $value} err]} {
                jlog inform "file: a trusted sender not synced: $err"
            }
        }
        foreach key [dict keys $before] {
            if {[dict exists $after $key]} continue
            if {[catch {$t own_delete $key} err]} {
                jlog inform "file: an untrusted sender not synced: $err"
            }
        }
    }

    # Another device's change, merged into the store: applied here (never
    # put back), told as file <TrustedSenders>.
    method SendersFromStore {key entry remote} {
        if {!$remote} return
        lassign [$self SendersTake [$self TrustedSenders] $key $entry] list changed
        if {$changed} { $self SetSenders $list [$self sendersTs] }
    }

    # {list changed}: $list with the store's entry $entry for $key taken
    # under the old list's rules per sender: a key naming no valid bare
    # JID, nor a valid room and an occupant id of at most SENDER_ATTR_MAX
    # characters, is left out, the nick cut to that; past SENDERS_MAX
    # senders none is added; a tombstone drops the sender.
    method SendersTake {list key entry} {
        set rest [string range $key [string length sender/] end]
        set slash [string first / $rest]
        if {$slash < 0} {
            if {$rest eq "" || ![jid valid $rest] || [jid resource $rest] ne ""
                    || [jid norm $rest] ne $rest} {
                return [list $list 0]
            }
            set e [dict create jid $rest]
        } else {
            set room [string range $rest 0 $slash-1]
            set occ [string range $rest $slash+1 end]
            if {$room eq "" || ![jid valid $room] || [jid norm [jid bare $room]] ne $room
                    || $occ eq "" || [string length $occ] > $SENDER_ATTR_MAX} {
                return [list $list 0]
            }
            set nick ""
            if {![dict get $entry del]
                    && ![catch {::tacky::core::json::parse [dict get $entry value]} v]
                    && ![catch {dict getdef $v nick ""} n]} {
                set nick [string range $n 0 $SENDER_ATTR_MAX-1]
            }
            set e [dict create room $room occupant_id $occ nick $nick]
        }
        set at [SendersFind $list $e]
        if {[dict get $entry del]} {
            if {$at < 0} { return [list $list 0] }
            return [list [lreplace $list $at $at] 1]
        }
        if {$at >= 0} {
            if {[lindex $list $at] eq $e} { return [list $list 0] }
            lset list $at $e
            return [list $list 1]
        }
        if {[llength $list] >= $SENDERS_MAX} { return [list $list 0] }
        lappend list $e
        return [list $list 1]
    }

    # sync:<Settled> of the verified tier: the move, once per device
    # (sync-0.md section 7.5). The old node is read first when this
    # device had a list or no device of ours moved yet (the store holds
    # no moved/autofetch-senders); a fresh device on an account already
    # moved moves what it has. A device without an OMEMO identity (state
    # local) puts its list into its local store and is not marked: the
    # move is made once it has one, so a device with no identity yet
    # neither skips the old node nor tells the account it was read.
    method SendersSettled {args} {
        if {[dict getdef $args -tier ""] ne "verified"} return
        if {[catch {$self SendersStore}]} return
        if {[$self SendersMoved]} {
            catch {$client pte_seal retire autofetch-senders}
            return
        }
        if {$SendersMoving} return
        if {[dict getdef $args -state ""] ne "ready"} {
            $self SendersMove 0
        } elseif {$SendersHeld || ![$client sync was_moved verified autofetch-senders]} {
            # -> SendersMove once the read is answered; a read that failed
            # moves nothing, read again next session (pte_seal -unread).
            set SendersMoving 1
            $client pte_seal want autofetch-senders
        } else {
            $self SendersMove
        }
    }

    # The list here into the store, each sender at the list's stamp (the
    # old list kept none of its own), puts only; then every entry the
    # store holds newer taken here; then, with $mark, the account and the
    # device marked moved and the old node dropped. A marker the store
    # refuses leaves the move to the next session.
    method SendersMove {{mark 1}} {
        set SendersMoving 0
        if {[$self SendersMoved] || [catch {$self SendersStore} t]} return
        set list [$self TrustedSenders]
        set ts [$self sendersTs]
        if {$ts > 0} {
            foreach e $list {
                if {[catch {$t own_set [SenderKey $e] [SenderValue $e] $ts} err]} {
                    jlog inform "file: a trusted sender not moved: $err"
                }
            }
        }
        set changed 0
        foreach {key entry} [$t own_list sender/ -deleted 1] {
            lassign [$self SendersTake $list $key $entry] list c
            if {$c} { set changed 1 }
        }
        if {$changed} { $self SetSenders $list $ts }
        if {!$mark} return
        if {[catch {$client sync mark_moved verified autofetch-senders} err]} {
            jlog inform "file: trusted senders not marked moved: $err"
            return
        }
        catch {$client pte_seal retire autofetch-senders}
    }

    # The old node's list, read once for the move: a newer one replaces
    # this one whole, as it did in 1.3.10. An entry that names no JID or
    # room and id is left out, a repeated one kept once, past SENDERS_MAX
    # none; an error for XML that is no such list.
    method ApplySendersItem {ts xml from} {
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "senders" || [dict get $node ns] ne $NS_SENDERS} {
            error "not a list of $NS_SENDERS"
        }
        set list {}
        xsearch $node sender -script e {
            if {[llength $list] >= $SENDERS_MAX} break
            set jid [xsearch $e -get @jid]
            set room [xsearch $e -get @room]
            set occ [xsearch $e -get @occupant-id]
            if {$jid ne ""} {
                if {![jid valid $jid] || [jid resource $jid] ne ""} continue
                set entry [dict create jid [jid norm $jid]]
            } elseif {$room ne "" && $occ ne "" && [jid valid $room]
                    && [string length $occ] <= $SENDER_ATTR_MAX} {
                set entry [dict create room [jid norm [jid bare $room]] occupant_id $occ \
                    nick [string range [xsearch $e -get @nick] 0 $SENDER_ATTR_MAX-1]]
            } else {
                continue
            }
            if {[SendersFind $list $entry] < 0} { lappend list $entry }
        }
        if {![string is entier -strict $ts] || $ts <= [$self sendersTs]} return
        $self SetSenders $list $ts
    }

    # The entries kept as text (the setting), each a dict; what is no
    # entry left out.
    proc SendersParse {raw} {
        if {$raw eq "" || [catch {llength $raw}]} { return {} }
        set out {}
        foreach e $raw {
            if {[catch {dict size $e}]} continue
            if {[dict exists $e jid] || ([dict exists $e room] && [dict exists $e occupant_id])} {
                if {[dict exists $e room] && ![dict exists $e nick]} { dict set e nick "" }
                lappend out $e
            }
        }
        return $out
    }

    proc SendersSame {a b} {
        if {[dict exists $a jid] || [dict exists $b jid]} {
            return [expr {[dict getdef $a jid ""] eq [dict getdef $b jid ""]}]
        }
        expr {[dict get $a room] eq [dict get $b room]
              && [dict get $a occupant_id] eq [dict get $b occupant_id]}
    }

    proc SendersFind {list entry} {
        set i 0
        foreach e $list {
            if {[SendersSame $e $entry]} { return $i }
            incr i
        }
        return -1
    }

    # A service of our own server (SenderIsContact): no localpart, no
    # resource, the domain the account's or a subdomain of it.
    method OwnService {from} {
        if {[catch {
            list [jid username $from] [jid resource $from] [jid domain $from]
        } parts]} { return 0 }
        lassign $parts user resource domain
        if {$user ne "" || $resource ne ""} { return 0 }
        return [host_within $domain [jid domain [$client cget -jid]]]
    }

    # Why an automatic fetch of $url sent by $from is not made, "" when it
    # is. "never" refuses all. Otherwise the sender must be one the policy
    # admits -- under `contacts` a mutual contact, ourselves, a room's
    # occupant the room shows to be one of those, or a trusted sender
    # (AdmitsSender); under `anyone` any sender -- wherever the url is,
    # and the url's host our own server's (the account's domain or a
    # subdomain: the upload service, a gateway such as tg.example.org)
    # unless `attachment_autofetch_foreign` allows any.
    method AutofetchRefusal {url from {occId ""}} {
        if {[$self AutofetchPolicy] eq "never"} {
            return autofetch-blocked
        }
        if {![$self AutofetchAllowed $from $occId]} { return autofetch-blocked }
        if {![$self AutofetchHostAllowed $url]} { return autofetch-foreign }
        return ""
    }

    # The setting `attachment_autofetch_foreign` (default 0): an automatic
    # fetch goes only to our own server -- the URL's host is the account's
    # domain or a subdomain of it (upload.example.org for example.org;
    # notexample.org is not) -- so a message cannot make the client dial an
    # address of the sender's choosing without a tap. An aesgcm:// URL is
    # judged by its https form. The user's own download is never gated.
    method AutofetchHostAllowed {url} {
        set v [tacky_setting_get $client attachment_autofetch_foreign 0]
        if {[string is boolean -strict $v] && $v} { return 1 }
        return [$self OwnHost $url]
    }

    # The redirect rule of an automatic fetch (StartFetch): a hop within
    # our own server is followed as the fetch began; one beyond it only
    # under `attachment_autofetch_foreign`, and then public-only from there
    # on (tacky/http's `public` answer), so our own server's redirect
    # cannot carry an automatic fetch to this machine or the LAN.
    method AutofetchHop {url} {
        if {[$self OwnHost $url]} { return 1 }
        if {[$self AutofetchHostAllowed $url]} { return public }
        return 0
    }

    # Whether $url's host is the account's domain or a subdomain of it.
    method OwnHost {url} {
        return [host_within [attachment_url_host $url] [jid domain [$client cget -jid]]]
    }

    # What a transfer is keyed by, and the url its <Update> echoes: the wire
    # url, or the local file when there is no url yet. Fixed by the pair, so a
    # caller can match an update without knowing which one we served.
    method SourceKey {url path} {
        return [if {$url ne ""} {string cat $url} else {string cat $path}]
    }

    # Resolve a download from one of our own files, served where it lies:
    # plaintext by definition, so it has a path.
    method ServeLocal {srcKey src cmd err} {
        set id [$self NewTransfer download $srcKey]
        $self AddWaiter $id $cmd $err
        dict set Transfers($id) localpath $src
        dict set Transfers($id) verified 1
        $self Terminal $id done
    }

    # Resolve a download from the cached copy of a url, plaintext or
    # ciphertext at rest; the setting is applied to it first (Settle).
    method ServeCached {srcKey full cmd err} {
        set id [$self NewTransfer download $srcKey]
        $self AddWaiter $id $cmd $err
        if {[catch {$self Settle $full $srcKey} err]} {
            $self Terminal $id failed "at rest: $err"
            return
        }
        $self Finish $id $full
    }

    # The tail every resolved download of a cached copy shares: the path of
    # the file at $full when it is plaintext, the flag when not, then done.
    method Finish {id full} {
        if {![info exists Transfers($id)]} return
        set url [dict get $Transfers($id) url]
        set hash [$self UrlHash $url]
        set row [$self AttachKeyRow $hash]
        if {$row eq {}} {
            dict set Transfers($id) localpath $full
        } else {
            dict set Transfers($id) encrypted 1
        }
        dict set Transfers($id) verified [$self Verified $hash]
        $self Terminal $id done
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
        set srcKey [$self SourceKey $opts(-url) $opts(-path)]

        # Join an in-flight download of the same source. The user's own
        # download that joins an automatic one lifts the autofetch gates from
        # it (LiftAutofetch): what the user asked for is never gated.
        if {[info exists DownloadByUrl($srcKey)]} {
            set live $DownloadByUrl($srcKey)
            $self AddWaiter $live $cmd $err
            if {!$opts(-auto) && [dict get $Transfers($live) auto]} {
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
            set full [$self AttachPath $url]
            set id [$self NewTransfer download $srcKey]
            $self AddWaiter $id $cmd $err
            if {[file isfile $full]} {
                if {[catch {$self Settle $full $url} err]} {
                    $self Terminal $id failed "at rest: $err"
                    return
                }
                $self Finish $id $full
            } else {
                $self Terminal $id failed "not received on this device"
            }
            return
        }

        # An MTProto secret chat's file (`mtproto:<id>/<chat tag>/<name>`,
        # mtproto.tcl): the cached plaintext, else fetched only when the
        # user asks (never automatically), the gateway asked for the
        # ciphertext's url first (FetchMtproto).
        if {[string match -nocase mtproto:* $url]} {
            set full [$self AttachPath $url]
            if {[file isfile $full]} {
                $self ServeCached $srcKey $full $cmd $err
                return
            }
            set id [$self NewTransfer download $srcKey]
            $self AddWaiter $id $cmd $err
            if {$opts(-auto)} {
                $self Terminal $id idle mtproto-lazy
                return
            }
            set DownloadByUrl($srcKey) $id
            dict set Transfers($id) tmpfile $full.part
            $self EmitUpdate $id
            if {[catch {$client mtproto FetchFile $url [mymethod OnMtprotoSource $id $full]} why]} {
                $self Terminal $id failed "download: $why"
            }
            return
        }

        # A Matrix file (`mxc://`, matrix.tcl): the cached copy, else the
        # gateway asked where its re-hosted copy is (FetchFile), that url
        # judged under the autofetch gates once known (it is the account's
        # own upload service, so an automatic fetch passes as any upload
        # does), fetched, and when the url carries a key, checked and
        # decrypted in OnDownloaded.
        if {[is_mxc_url $url]} {
            set full [$self AttachPath $url]
            if {[file isfile $full]} {
                $self ServeCached $srcKey $full $cmd $err
                return
            }
            set max [download_cap [expr {$opts(-auto) ? [$self AutofetchMax] : 0}] $cap]
            set id [$self NewTransfer download $srcKey "" $max]
            $self AddWaiter $id $cmd $err
            dict set Transfers($id) auto [expr {$opts(-auto) ? 1 : 0}]
            dict set Transfers($id) from $opts(-from)
            dict set Transfers($id) occupant_id $opts(-occupant_id)
            # A keyed url's GET brings ciphertext only (OpenFile decrypts
            # it here): a sealed transfer (transfer.tcl -sealed).
            dict set Transfers($id) sealed [is_mxc_keyed_url $url]
            if {$opts(-auto) && [$self AutofetchPolicy] eq "never"} {
                $self Terminal $id idle autofetch-blocked
                return
            }
            # Only a Matrix chat's sender has its files fetched through the
            # account's Matrix gateway by themselves: an mxc:// in any other
            # chat would have the gateway fetch from a homeserver the sender
            # chose. A download the user asks for goes.
            # (megolm/0's https form names the sender's own upload host,
            # which the host rule judges below as it does any share's.)
            if {$opts(-auto) && ![is_megolm_https_url $url] && !([$client has matrix]
                    && ![catch {$client matrix IsMatrix $opts(-from)} m] && $m)} {
                $self Terminal $id idle autofetch-blocked
                return
            }
            set DownloadByUrl($srcKey) $id
            dict set Transfers($id) tmpfile $full.part
            $self EmitUpdate $id
            if {![$client has matrix]} {
                $self Terminal $id failed "download: no Matrix module"
                return
            }
            if {[catch {$client matrix FetchFile $url [mymethod OnMatrixSource $id $full]} why]} {
                $self Terminal $id failed "download: $why"
            }
            return
        }

        # Past the local file a url is the only source left, including for a
        # send whose file has since been deleted. One we cannot fetch ends here.
        if {![is_remote_attachment_url $url]} {
            set id [$self NewTransfer download $srcKey]
            $self AddWaiter $id $cmd $err
            $self Terminal $id failed [expr {$url eq ""
                ? "file not readable" : "unsupported url scheme"}]
            return
        }

        # A url is peer data: it names our cache entry by hash, and is never
        # opened where it points.
        set full [$self AttachPath $url]
        if {[file isfile $full]} {
            $self ServeCached $srcKey $full $cmd $err
            return
        }

        # Gated below the on-disk lookups: tightening the policy must not blank
        # an image already fetched.
        if {$opts(-auto)} {
            set refusal [$self AutofetchRefusal $url $opts(-from) $opts(-occupant_id)]
            if {$refusal ne ""} {
                set id [$self NewTransfer download $srcKey]
                $self AddWaiter $id $cmd $err
                $self Terminal $id idle $refusal
                return
            }
        }

        # Fresh remote download. An aesgcm:// URL fetches its https:// form;
        # the ciphertext lands in .part and is decrypted in OnDownloaded.
        set max [download_cap [expr {$opts(-auto) ? [$self AutofetchMax] : 0}] $cap]
        set id [$self NewTransfer download $srcKey "" $max]
        $self AddWaiter $id $cmd $err
        dict set Transfers($id) auto [expr {$opts(-auto) ? 1 : 0}]
        dict set Transfers($id) from $opts(-from)
        dict set Transfers($id) occupant_id $opts(-occupant_id)
        set DownloadByUrl($srcKey) $id
        set fetchUrl $url
        set parsed [aesgcm_parse $url]
        set cbc [aescbc_parse $url]
        if {$parsed ne ""} {
            lassign $parsed fetchUrl iv key
            dict set Transfers($id) mediakey $key
            dict set Transfers($id) mediaiv  $iv
        } elseif {$cbc ne ""} {
            lassign $cbc fetchUrl iv key
            dict set Transfers($id) cbckey $key
            dict set Transfers($id) cbciv  $iv
        } elseif {[is_media_key_url $url]} {
            # The scheme with no key that could open what it names: nothing
            # to fetch, as for a scheme we do not fetch at all.
            $self Terminal $id failed "malformed [lindex [split $url :] 0] url"
            return
        }
        file mkdir [file dirname $full]
        # Terminal drops tmpfile, covering every failure path including an
        # abort from inside ProgressCb. The backend owns the file while it
        # runs: opened by the request, closed before -command runs, or by
        # cancel. The size cap goes along as -max-bytes so a backend stops
        # reading at it; ProgressCb judges the Content-Length first.
        dict set Transfers($id) tmpfile $full.part
        dict set Transfers($id) fetchurl $fetchUrl
        $self EmitUpdate $id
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
    # public-only too (transfer.tcl -public: https, no address of this
    # device or a private network, every redirect hop the same, never
    # through a proxy), so a contact's share cannot make the client GET
    # http://127.0.0.1:PORT/... or probe the LAN on arrival. Our own server
    # may be on a LAN or this machine (a self-hosted or test server) and is
    # the one host trusted for it; a redirect from it to any other host
    # makes the rest of the fetch public-only (AutofetchHop). The
    # user's own tap is not gated: it may fetch what it names, plain http
    # and private addresses included, as a browser would.
    method StartFetch {id full} {
        set t $Transfers($id)
        set rule {}
        if {[dict get $t auto]} {
            set rule [list -redirect-allowed [mymethod AutofetchHop]]
            if {![$self OwnHost [dict get $t fetchurl]]} { lappend rule -public 1 }
        }
        # The .part an earlier try of the same fetch left (KeepPartial) is
        # continued from its end: its ciphertext or bytes resumed as bytes,
        # and judged, decrypted and checked whole in OnDownloaded as any.
        dict set Transfers($id) resume {}
        if {[info exists Partials($full.part)]} {
            set k $Partials($full.part)
            unset Partials($full.part)
            if {[dict get $k fetchurl] eq [dict get $t fetchurl]
                    && ![catch {file size $full.part} size] && $size == [dict get $k size]} {
                dict set Transfers($id) resume [list $size [dict get $k validator]]
                lappend rule -offset $size -if-range [dict get $k validator]
            }
        }
        if {[catch {
            $self Watch $id
            set tok [$self Transfer request -method GET -url [dict get $t fetchurl] \
                -file $full.part -timeout $BACKSTOP_MS -max-bytes [dict get $t maxbytes] \
                -progress [mymethod ProgressCb $id] {*}$rule \
                -sealed [dict getdef $t sealed 0] \
                -command [mymethod OnDownloaded $id $full]]
            dict set Transfers($id) httptoken $tok
        } err]} {
            $self Terminal $id failed "download: $err"
        }
    }

    # A download answered 429 or 503 (M5 of the gateway review: a
    # gateway's per-account stream cap, a limiter before it, a service
    # restarting) is asked again after the answer's Retry-After, at most
    # RETRY_AFTER_MAX_S, or RETRY_BASE_MS doubling when it names none (the
    # host backend never does), RETRY_TRIES times; 1 when it will be. The
    # wait is the transfer's timer, so a cancel or the end stops it, and
    # the host sees the transfer go on, never failed in between.
    typevariable RETRY_TRIES 2
    typevariable RETRY_BASE_MS 3000
    typevariable RETRY_AFTER_MAX_S 60
    method RetryLater {id full result} {
        set tries [dict getdef $Transfers($id) retries 0]
        if {$tries >= $RETRY_TRIES} { return 0 }
        dict set Transfers($id) retries [incr tries]
        set ms [expr {$RETRY_BASE_MS << ($tries - 1)}]
        set ra [dict getdef $result retry_after ""]
        if {[::tacky::xmpp::isint $ra]} {
            set ms [expr {max(min($ra, $RETRY_AFTER_MAX_S), 1) * 1000}]
        }
        jlog inform "download of [log_url [dict get $Transfers($id) url]]: HTTP [dict get $result code], again in $ms ms ($tries of $RETRY_TRIES)"
        # A resume's .part is as it was (an answer other than 200 or 206 to
        # a Range is not written to it) and is continued by the next ask.
        set resume [dict getdef $Transfers($id) resume {}]
        if {[llength $resume] == 2} {
            set Partials($full.part) [dict create size [lindex $resume 0] \
                validator [lindex $resume 1] fetchurl [dict get $Transfers($id) fetchurl] \
                at [tacky::clock milliseconds]]
        } else {
            catch {file delete -- $full.part}
        }
        dict set Transfers($id) httptoken ""
        catch {tacky::clock after cancel [dict get $Transfers($id) timer]}
        dict set Transfers($id) timer [tacky::clock after $ms [mymethod Refetch $id [dict get $Transfers($id) serial] $full]]
        return 1
    }

    method Refetch {id serial full} {
        if {![$self Current $id $serial]} return
        dict set Transfers($id) timer ""
        dict set Transfers($id) loaded 0
        dict set Transfers($id) lastfrac -1
        $self StartFetch $id $full
    }

    # A download that ended short ($result an error, $why its words): its
    # .part marked to be kept for a resume (Terminal, KeepPartial) when the
    # end was a stall, a cancel, a timeout or the network, and an answer
    # named a validator for what it wrote (transfer.tcl's `validator`), or
    # the .part this try resumed is as it was. Not for an end of the gates'
    # (the size cap, a refused redirect) nor for one a check of the whole
    # made.
    method MarkPartial {id result why} {
        set t $Transfers($id)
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
        if {$v ne ""} { dict set Transfers($id) keeppart $v }
    }

    # The gateway's answer for an MTProto secret chat's file: the https url
    # of its ciphertext (fetched as any download, under the user's gates),
    # with the key and iv OnDownloaded decrypts it with (AES-256-IGE,
    # mtproto.tcl OpenFile) and the size it is cut to; a sticker or GIF
    # of the network's own (kind document) is plaintext.
    method OnMtprotoSource {id full verdict answer} {
        if {![info exists Transfers($id)]} return
        if {$verdict ne "ok"} {
            $self Terminal $id failed $answer
            return
        }
        dict set Transfers($id) fetchurl [dict get $answer url]
        if {[dict get $answer kind] eq "encrypted"} {
            dict set Transfers($id) igekey [dict get $answer key]
            dict set Transfers($id) igeiv [dict get $answer iv]
            dict set Transfers($id) igesize [dict get $answer size]
        }
        file mkdir [file dirname $full]
        $self StartFetch $id $full
    }

    # The gateway's answer for a Matrix file: the https url of its copy
    # (the ciphertext's for an encrypted one), judged now under the gates
    # an automatic fetch has (the host rule and the size cap, the size the
    # gateway's), with the key, iv and hash OnDownloaded checks and
    # decrypts it with (matrix.tcl OpenFile).
    method OnMatrixSource {id full verdict answer} {
        if {![info exists Transfers($id)]} return
        if {$verdict ne "ok"} {
            $self Terminal $id failed $answer
            return
        }
        set t $Transfers($id)
        set u [dict get $answer url]
        if {[dict get $t auto]} {
            set refusal [$self AutofetchRefusal $u [dict get $t from] \
                [dict getdef $t occupant_id ""]]
            if {$refusal ne ""} {
                $self Terminal $id idle $refusal
                return
            }
            if {[dict get $t maxbytes] > 0 && [dict get $answer size] > [dict get $t maxbytes]} {
                $self Terminal $id idle autofetch-too-large
                return
            }
        }
        dict set Transfers($id) fetchurl $u
        if {[dict get $answer key] ne ""} {
            dict set Transfers($id) mxckey [dict get $answer key]
            dict set Transfers($id) mxciv [dict get $answer iv]
            dict set Transfers($id) mxcsha [dict get $answer sha256]
        }
        file mkdir [file dirname $full]
        $self StartFetch $id $full
    }

    # The user asked for a file an automatic fetch is already getting: the
    # fetch becomes the user's, with no size cap and no foreign-host rule.
    # The backend was given those gates with
    # the request, so the request is withdrawn silently and made again under
    # the same transfer id; the host sees one transfer start over.
    method LiftAutofetch {id} {
        dict set Transfers($id) auto 0
        dict set Transfers($id) maxbytes 0
        set tok [dict get $Transfers($id) httptoken]
        if {$tok eq "" || ![dict exists $Transfers($id) fetchurl]} return
        dict set Transfers($id) httptoken ""
        catch {$self Transfer forget $tok}
        dict set Transfers($id) loaded 0
        dict set Transfers($id) lastfrac -1
        $self StartFetch $id [file rootname [dict get $Transfers($id) tmpfile]]
    }

    # A completed exchange arrives as status ok with the HTTP code, whatever
    # it was; anything not 2xx is a failure here. A backend that hit the
    # size cap before any progress reached ProgressCb says "too large", and
    # that is the cap's idle end, not a failure.
    method OnDownloaded {id full token result} {
        if {![info exists Transfers($id)]} return
        set st [dict get $result status]
        set nc [dict get $result code]
        if {$st ne "ok" && [dict exists $result error]
                && [dict get $result error] eq "too large"} {
            $self Abort $id idle autofetch-too-large
            return
        }
        if {$st ne "ok" && [dict exists $result error]
                && [string match "redirect refused: *" [dict get $result error]]} {
            jlog inform "autofetch of [log_url [dict get $Transfers($id) url]] was redirected\
                outside the account's domain: [log_redact [dict get $result error]]"
            $self Terminal $id idle autofetch-foreign
            return
        }
        if {$st eq "ok" && $nc in {429 503} && [$self RetryLater $id $full $result]} return
        set resume [dict getdef $Transfers($id) resume {}]
        if {[llength $resume] == 2 && (($st eq "ok" && $nc == 416)
                || ($st ne "ok" && [regexp {^(bad Content-Range: |cannot resume )} \
                    [dict getdef $result error ""]]))} {
            # Asked from the end of the .part: a 416 naming that length is
            # the file whole already (held to this transfer's cap, which the
            # fetch that left the .part may not have had); any other, a 206
            # starting elsewhere or a .part that is no longer the one left
            # start again, once.
            set max [dict get $Transfers($id) maxbytes]
            if {$st eq "ok" && $max > 0 && [lindex $resume 0] > $max} {
                $self Abort $id idle autofetch-too-large
                return
            }
            if {$st eq "ok" && [dict getdef $result length ""] eq [lindex $resume 0]} {
                set nc 200
            } elseif {![dict getdef $Transfers($id) restarted 0]} {
                jlog inform "download of [log_url [dict get $Transfers($id) url]]: the resume did not hold, from the start again"
                dict set Transfers($id) restarted 1
                dict set Transfers($id) httptoken ""
                dict set Transfers($id) loaded 0
                dict set Transfers($id) lastfrac -1
                $self StartFetch $id $full
                return
            }
        }
        if {$st ne "ok" || $nc < 200 || $nc >= 300} {
            set why [dict getdef $result error "http status=$st code=$nc"]
            if {$st ne "ok"} { $self MarkPartial $id $result $why }
            $self Terminal $id failed "download: $why"
            return
        }
        # The URL that answered, when the backend says (a redirect was
        # followed). The builtin backend already refused a foreign hop before
        # dialing it (-redirect-allowed); this is the backstop for the host
        # backend, which cannot be told the rule. The host gate above judged
        # the URL the message named;
        # an automatic fetch a redirect carried to a host the gate refuses
        # is dropped here, the bytes deleted with the .part (Terminal), the
        # row left idle as a declined autofetch is. The user's own download
        # keeps the file, the redirect noted in the log.
        set answered [dict getdef $result url ""]
        if {$answered ne "" && [attachment_url_host $answered] ne
                [attachment_url_host [dict get $Transfers($id) url]]} {
            if {[dict get $Transfers($id) auto] && ![$self AutofetchHostAllowed $answered]} {
                jlog inform "autofetch of [log_url [dict get $Transfers($id) url]] was redirected\
                    to [attachment_url_host $answered], outside the account's domain: dropped"
                $self Terminal $id idle autofetch-foreign
                return
            }
            jlog inform "download of [log_url [dict get $Transfers($id) url]] answered by\
                [attachment_url_host $answered]"
        }
        # The bytes are judged before anything is kept: an OMEMO share's GCM
        # tag in either at-rest mode, and the hash its share advertised
        # (XEP-0300 in the
        # XEP-0446 or XEP-0385 metadata, ExpectHashes), of the plaintext. A
        # file that fails either is refused, the .part deleted (Terminal).
        # An OMEMO share is read whole once, as the decrypt needs it; a plain
        # one is hashed from the file in pieces, and with no hash to check it
        # by is not read at all: a user's download has no size cap.
        # An MTProto secret chat's file: its key's fingerprint was checked
        # before the fetch; it is opened in memory and kept at rest as the
        # mode says (KeepMtproto), cut to the plaintext's size. A document
        # of the network's own (a sticker, a GIF) is plaintext already and is
        # kept the same way.
        if {[string match -nocase mtproto:* [dict get $Transfers($id) url]]} {
            set ige [expr {[dict getdef $Transfers($id) igekey ""] ne ""}]
            if {[catch {
                if {$ige} {
                    set plain [$client mtproto OpenFile $full.part \
                        [dict get $Transfers($id) igekey] [dict get $Transfers($id) igeiv] \
                        [dict get $Transfers($id) igesize]]
                } else {
                    set plain [read_file $full.part]
                }
                $self KeepMtproto [dict get $Transfers($id) url] $full $plain
                file delete -- $full.part
            } why]} {
                unset -nocomplain plain
                $self Terminal $id failed [expr {$ige ? "decrypt: $why" : "at rest: $why"}]
                return
            }
            unset plain
            $self RecordVerified [$self UrlHash [dict get $Transfers($id) url]] $ige
            $self Finish $id $full
            return
        }
        # A Matrix file: the ciphertext checked against the hash its event
        # carried and opened in memory (the key, iv and hash are the row's
        # url's), then kept at rest as the mode says, as a secret chat's
        # (KeepMtproto: on the fly sealed under a key row of its own, so
        # `file read` answers it); a plain mxc is kept as it came, as any
        # plain share.
        if {[is_mxc_url [dict get $Transfers($id) url]]} {
            set key [dict getdef $Transfers($id) mxckey ""]
            if {$key eq ""} {
                if {[catch {file rename -force -- $full.part $full} why]} {
                    $self Terminal $id failed "at rest: $why"
                    return
                }
                $self RecordVerified [$self UrlHash [dict get $Transfers($id) url]] 0
                $self Finish $id $full
                return
            }
            if {[catch {
                set plain [$client matrix OpenFile $full.part $key \
                    [dict get $Transfers($id) mxciv] [dict get $Transfers($id) mxcsha]]
                $self KeepMtproto [dict get $Transfers($id) url] $full $plain
                file delete -- $full.part
            } why]} {
                unset -nocomplain plain
                $self Terminal $id failed "decrypt: $why"
                return
            }
            unset plain
            $self RecordVerified [$self UrlHash [dict get $Transfers($id) url]] 1
            $self Finish $id $full
            return
        }
        # A XEP-0448 aes-256-cbc-pkcs7 file (aescbc://): opened
        # in memory, and kept only when a hash its share advertised matches
        # the plaintext -- CBC has no tag, so the hash is all that tells the
        # file from bytes a server flipped. Any sender's record judges it:
        # the url names the key, so only whoever had the share could have
        # recorded hashes for it. Kept at rest as a Matrix file is.
        if {[dict getdef $Transfers($id) cbckey ""] ne ""} {
            set url [dict get $Transfers($id) url]
            if {[catch {
                ::tacky::crypto::aes_cbc_decrypt [dict get $Transfers($id) cbckey] \
                    [dict get $Transfers($id) cbciv] [read_file $full.part]
            } plain]} {
                $self Terminal $id failed "decrypt: $plain"
                return
            }
            set verdict [$self AnyHashVerdict $url $plain]
            $self NoteHashVerdict $url [$self ExpectedHashes $url] $verdict
            if {$verdict ne "ok"} {
                unset plain
                $self Terminal $id failed [expr {$verdict eq "mismatch" ? "hash mismatch"
                    : "decrypt: no hash to check an aes-256-cbc file by"}]
                return
            }
            if {[catch {
                set sha [binary encode base64 [hash_digest sha-256 $plain]]
                $self KeepMtproto $url $full $plain
                file delete -- $full.part
            } why]} {
                unset plain
                $self Terminal $id failed "at rest: $why"
                return
            }
            unset plain
            $self RecordVerified [$self UrlHash $url] 1
            $self RecordSha256 $url $sha
            $self Finish $id $full
            return
        }
        set mediakey [dict get $Transfers($id) mediakey]
        set url [dict get $Transfers($id) url]
        set from [dict get $Transfers($id) from]
        set judging [$self JudgingHashes [$self HashRecords $url] $from]
        set verdict unknown
        # The plaintext's SHA-256, kept for a forward (RecordSha256).
        set sha ""
        set onTheFly [$self OnTheFly]
        if {$mediakey eq "" && [$self HashesToCheck $url $from]} {
            if {[catch {$self HashVerdictFile $url $from $full.part} verdict]} {
                $self Terminal $id failed "read: $verdict"
                return
            }
            # The share's own, which the bytes have just matched.
            if {$verdict eq "ok"} {
                foreach pair $judging {
                    if {[lindex $pair 0] eq "sha-256"} {
                        set sha [binary encode base64 [binary decode base64 [lindex $pair 1]]]
                    }
                }
            }
        } elseif {$mediakey ne ""} {
            # Opened a piece at a time, never whole in memory: its tag
            # checked and its digests taken in one pass, the plaintext
            # written beside the .part only when that is what is kept (a
            # .part too, so that one a crash leaves is no kept file:
            # CachedFile, SweepStaged).
            set algos [lsort -unique [concat sha-256 [lmap pair $judging {
                if {[lindex $pair 0] ni [hash_algos]} continue
                lindex $pair 0
            }]]]
            if {[catch {::tacky::omemo::media_digest_file $mediakey \
                    [dict get $Transfers($id) mediaiv] $full.part \
                    [if {$onTheFly} {string cat ""} else {string cat $full.plain.part}] $algos} digests]} {
                $self Terminal $id failed "decrypt: $digests"
                return
            }
            set verdict [HashCheckWith $judging [list apply {{digests algo _} {
                dict get $digests $algo
            }} $digests] ""]
            set sha [binary encode base64 [dict get $digests sha-256]]
        }
        $self NoteHashVerdict $url $judging $verdict
        if {$verdict eq "mismatch"} {
            catch {file delete -- $full.plain.part}
            $self Terminal $id failed "hash mismatch"
            return
        }
        # Checked: a hash we compute matched, or the tag held (the decrypt).
        set verified [expr {$verdict eq "ok" || $mediakey ne ""}]
        if {[catch {
            if {$mediakey ne "" && !$onTheFly} {
                # Keeping decrypted: a plain file from here on.
                file rename -force -- $full.plain.part $full
                file delete -- $full.part
            } else {
                # Kept exactly as downloaded -- for an OMEMO share that is
                # the ciphertext, with its transit key recorded for `read`
                # to decrypt on demand; a plain share is plaintext either way.
                file rename -force -- $full.part $full
                if {$mediakey ne ""} {
                    $self StoreAttachKey [$self UrlHash [dict get $Transfers($id) url]] \
                        [dict get $Transfers($id) mediaiv] $mediakey
                }
            }
            $self RecordVerified [$self UrlHash [dict get $Transfers($id) url]] $verified
            $self RecordSha256 $url $sha
        } err]} {
            catch {file delete -- $full.plain.part}
            $self Terminal $id failed "at rest: $err"
            return
        }
        unset -nocomplain bytes plain
        if {![info exists Transfers($id)]} return
        $self Finish $id $full
    }

    # Whether a url's shares advertised a hash HashVerdict would check for a
    # download from $from: one in a function this build computes.
    method HashesToCheck {url from} {
        foreach pair [$self JudgingHashes [$self HashRecords $url] $from] {
            if {[lindex $pair 0] in [hash_algos]} { return 1 }
        }
        return 0
    }

    # ExpectHashes -url U -hashes {{algo base64} ...} [-from SENDER]: what a
    # share said its file hashes to (the <hash/> of its XEP-0446 or XEP-0385
    # metadata, message.tcl's ParseMessage), kept under the url's hash beside
    # the key row, per sender, and checked against the plaintext when the
    # download lands (HashVerdict). Anyone can repeat a url, so one sender's
    # hashes never judge another's share: else a stranger who names a url
    # with a bogus hash would make its download refuse for good. Two shares of
    # one sender that disagree make the download refuse (hash_check wants
    # every hash we can compute to match). A `p2p:` url is the direct
    # transfer's to check (jinglefile.tcl) and is not recorded.
    method ExpectHashes {args} {
        array set opts {-url "" -hashes {} -from ""}
        array set opts $args
        set url $opts(-url)
        # A url, or the key message.tcl keeps a share's hashes under until a
        # later <sources/> brings its url (sfs_hash_key).
        if {!([is_remote_attachment_url $url] || [string match sfs:* $url])
                || [llength $opts(-hashes)] == 0} return
        set recs [$self HashRecords $url]
        set from $opts(-from)
        # A url named by many keeps a bounded record: the first senders.
        if {![dict exists $recs $from] && [dict size $recs] >= 16} return
        set have [dict getdef $recs $from {}]
        set merged $have
        foreach pair $opts(-hashes) {
            if {[llength $pair] != 2} continue
            lassign $pair algo value
            set pair [list [string tolower $algo] [string trim $value]]
            if {$pair ni $merged} { lappend merged $pair }
        }
        # A url named over and over keeps a bounded record.
        set merged [lrange $merged 0 15]
        if {$merged eq $have} return
        dict set recs $from $merged
        [$client store] commit [list \
            [::tacky::core::storage::op_module_put_text [$client account_id] \
                attachment_hashes [$self UrlHash $url] $recs] \
            [::tacky::core::storage::op_module_delete [$client account_id] \
                attachment_hash [$self UrlHash $url]]]
    }

    # sender -> {{algo base64} ...} for a url, {} for none: module
    # `attachment_hashes`. A record from before they were kept per sender
    # (module `attachment_hash`, a plain list of pairs) is the unknown
    # sender's, "", until the url's next share rewrites it.
    method HashRecords {url} {
        if {$url eq ""} { return {} }
        set store [$client store]
        set acc [$client account_id]
        set hash [$self UrlHash $url]
        if {[catch {$store module_get_text $acc attachment_hashes $hash} recs]
                || [catch {dict size $recs}]} {
            set recs {}
        }
        if {![catch {$store module_get_text $acc attachment_hash $hash} old]
                && $old ne "" && ![dict exists $recs ""]} {
            dict set recs "" $old
        }
        return $recs
    }

    # The record key standing for $from: the sender itself, or its bare JID
    # when shares were recorded under that (a 1:1 chat's sender); "" when
    # $from has no record.
    method HashSender {recs from} {
        if {$from eq ""} { return "" }
        if {[dict exists $recs $from]} { return $from }
        # A room share is kept under its sharer's occupant-id when the room
        # vouches for it (message.tcl HashAuthorKey): room/nick stands for
        # whoever holds that nick now.
        if {![catch {$client message hashAuthor $from} k] && [dict exists $recs $k]} {
            return $k
        }
        if {![jid valid $from]} { return "" }
        set bare [jid bare $from]
        if {$bare ne $from && [dict exists $recs $bare]} { return $bare }
        return ""
    }

    # The {algo base64} pairs advertised for a url: $from's when given,
    # every sender's together otherwise; {} for none.
    method ExpectedHashes {url {from ""}} {
        set recs [$self HashRecords $url]
        if {$from ne ""} {
            set k [$self HashSender $recs $from]
            return [expr {$k eq "" ? {} : [dict get $recs $k]}]
        }
        set out {}
        dict for {k pairs} $recs {
            foreach p $pairs { if {$p ni $out} { lappend out $p } }
        }
        return $out
    }

    # What a download said of the hashes $pairs that judged it, kept beside
    # them (module `attachment_hash_failed`, the pairs that did not match):
    # a mismatch leaves no file, and those are not to be told anyone as the
    # file's (ForwardHashes) until a download matches.
    method NoteHashVerdict {url pairs verdict} {
        set failed [$self FailedHashes $url]
        switch -- $verdict {
            mismatch { set now [lsort -unique [concat $failed $pairs]] }
            ok { set now [lmap p $failed { if {$p in $pairs} continue; set p }] }
            default return
        }
        if {$verdict eq "mismatch"} { $self RecordSha256 $url "" }
        if {$now eq $failed} return
        set hash [$self UrlHash $url]
        set acc [$client account_id]
        [$client store] commit [list [expr {[llength $now]
            ? [::tacky::core::storage::op_module_put_text $acc attachment_hash_failed $hash $now]
            : [::tacky::core::storage::op_module_delete $acc attachment_hash_failed $hash]}]]
    }

    method FailedHashes {url} {
        if {[catch {[$client store] module_get_text [$client account_id] \
                attachment_hash_failed [$self UrlHash $url]} pairs]} { return {} }
        return $pairs
    }

    # The hashes a forward of $from's share of $url tells of the file
    # (message.tcl WithShareHash), as {algo base64} pairs: the SHA-256 of
    # the plaintext as the download that kept it took it (RecordSha256),
    # else of the file when it is here -- our own at $path, or one kept
    # before that record -- hashed once and recorded; else those $from's share gave of
    # it, unchecked as they are, but for one a download did not match, a
    # function given two values, and what is no digest of its function.
    # Both are of the plaintext: XEP-0446's <hash/>, in a XEP-0448 share
    # too, is the original file's.
    method ForwardHashes {url from {path ""}} {
        set sha [$self Sha256Of $url]
        if {$sha eq ""} {
            if {[catch {$self PlainSha256 $url $path} sha]} {
                jlog debug "file: the file here was not hashed for a forward: [log_redact $sha]"
                set sha ""
            } elseif {$sha ne ""} {
                $self RecordSha256 $url $sha
            }
        }
        if {$sha ne ""} { return [list [list sha-256 $sha]] }
        if {$from eq ""} { return {} }
        set failed [$self FailedHashes $url]
        set lengths {sha-1 20 sha-256 32 sha-512 64 sha3-256 32 sha3-512 64
            blake2b-256 32 blake2b-512 64}
        set by {}
        foreach pair [$self ExpectedHashes $url $from] {
            lassign $pair algo value
            if {$pair in $failed || ![dict exists $lengths $algo]
                    || [catch {binary decode base64 -strict $value} raw]
                    || [string length $raw] != [dict get $lengths $algo]} continue
            dict lappend by $algo [list $algo $value]
        }
        set out {}
        dict for {algo pairs} $by {
            if {[llength $pairs] == 1} { lappend out [lindex $pairs 0] }
        }
        return $out
    }

    # The SHA-256 (base64) of the plaintext $url names, module
    # `attachment_sha256` under its hash; "" for none known.
    method Sha256Of {url} {
        if {[catch {[$client store] module_get_text [$client account_id] \
                attachment_sha256 [$self UrlHash $url]} sha]} { return "" }
        return $sha
    }

    method RecordSha256 {url sha} {
        if {$sha eq [$self Sha256Of $url]} return
        set hash [$self UrlHash $url]
        set acc [$client account_id]
        [$client store] commit [list [expr {$sha ne ""
            ? [::tacky::core::storage::op_module_put_text $acc attachment_sha256 $hash $sha]
            : [::tacky::core::storage::op_module_delete $acc attachment_sha256 $hash]}]]
    }

    # The SHA-256, base64, of our own file at $path or of the plaintext of
    # the cached copy of $url; "" when neither is here. The copy is read as
    # it lies, no scratch file made and nothing sealed or unsealed: under
    # its key row; one without is a plaintext unless the url's own key or
    # another account's row opens it, as Seal has it.
    method PlainSha256 {url path} {
        if {$path ne "" && [file isfile $path]} { return [sha256_file_b64 $path] }
        if {![is_cached_attachment_url $url]} { return "" }
        set hash [$self UrlHash $url]
        set full [$self AttachPath $url $hash]
        if {![file isfile $full]} { return "" }
        set row [$self AttachKeyRow $hash]
        if {$row ne {}} { return [SealedSha256 $row $full] }
        if {[is_media_key_url $url]} {
            set rows [dict values [$self OtherAccountRows $hash]]
            set parsed [aesgcm_parse $url]
            if {$parsed ne ""} { set rows [linsert $rows 0 [lrange $parsed 1 2]] }
            foreach row [lsort -unique $rows] {
                if {[llength $row] == 2 && ![catch {SealedSha256 $row $full} sha]} { return $sha }
            }
        }
        return [sha256_file_b64 $full]
    }

    # The SHA-256, base64, of what $full, sealed under {iv key}, opens to.
    proc SealedSha256 {row full} {
        lassign $row iv key
        return [binary encode base64 \
            [dict get [::tacky::omemo::media_digest_file $key $iv $full "" sha-256] sha-256]]
    }

    # The pairs that judge a download from $from: that sender's (HashSender)
    # when it is named; with none named, only the hashes recorded with no
    # sender (a record from before they were kept per sender, or a share
    # whose sender was not given), the share's own as far as we know. Any
    # other sender's are not the share's, so those leave the download
    # unverified rather than blocked.
    method JudgingHashes {recs from} {
        if {$from eq ""} { return [dict getdef $recs "" {}] }
        set k [$self HashSender $recs $from]
        return [expr {$k eq "" ? {} : [dict get $recs $k]}]
    }

    # Whether $bytes are the file the url's share advertised: ok, mismatch
    # or unknown (hash_check) against the share's own hashes (JudgingHashes);
    # a share with none leaves it unknown.
    method HashVerdict {url from bytes} {
        return [hash_check [$self JudgingHashes [$self HashRecords $url] $from] $bytes]
    }

    # HashVerdict over the file at $path, hashed in pieces.
    method HashVerdictFile {url from path} {
        return [hash_file_check [$self JudgingHashes [$self HashRecords $url] $from] $path]
    }

    # Whether $bytes are what any of the url's shares advertised, for a
    # cached file no share is being downloaded for (Unseal): ok when some
    # sender's hashes match them, mismatch only when some mismatch and none
    # match, unknown when there is nothing to check.
    method AnyHashVerdict {url bytes} {
        set recs [$self HashRecords $url]
        set verdict unknown
        dict for {k pairs} $recs {
            switch -- [hash_check $pairs $bytes] {
                ok { return ok }
                mismatch { set verdict mismatch }
            }
        }
        return $verdict
    }

    # --- At rest: the mode, the sweep, the read cache --------------------

    # Whether OMEMO files stay ciphertext on disk (MEDIA.md §0.2): unless
    # the installation setting `keep_attachments_decrypted` is 1, they do.
    method OnTheFly {} {
        return [expr {[tacky_setting_get $client keep_attachments_decrypted 0] ne "1"}]
    }

    # Apply the mode to a cached copy on first access: on the fly, a
    # plaintext OMEMO file (from a keep-decrypted spell) is sealed; keeping
    # decrypted, a ciphertext one is decrypted in place and loses its key
    # row. A plain share has no key and is never touched; a direct (`p2p:`)
    # file is only ever unsealed, as its url carries no key to seal under.
    method Settle {full url} {
        if {[is_p2p_url $url]} {
            if {[$self OnTheFly]} return
            set hash [$self UrlHash $url]
            set row [$self AttachKeyRow $hash]
            if {$row ne {}} { $self Unseal $hash $full $row $url }
            return
        }
        if {![is_media_key_url $url] && ![string match -nocase mtproto:* $url]
                && ![is_mxc_keyed_url $url]} return
        set hash [$self UrlHash $url]
        $self FinishSeal $hash $full
        set row [$self AttachKeyRow $hash]
        if {[$self OnTheFly]} {
            if {$row eq {}} { $self Seal $hash $full $url }
        } elseif {$row ne {}} {
            $self Unseal $hash $full $row $url
        }
    }

    # Bring a cached OMEMO file with no key row back to ciphertext and record
    # its key row: the key and iv are the url's own, so the file becomes the
    # bytes the share was downloaded as. A file that already decrypts under
    # them (another account of this install sealed it, or kept it so) is
    # only given the row. One that opens under another account's row is
    # ciphertext too, sealed under a key of that account's own (an alpha1
    # on-the-fly seal, or storage encrypt before it took the url's key):
    # this account takes that row and the file is left as it is, where a
    # second layer would lose it for both. A url with no usable key is left
    # alone.
    method Seal {hash full url} {
        # An MTProto secret chat's file: its url carries no key, so a
        # plaintext one is sealed under a fresh key (KeepMtproto), unless
        # another account's row opens it already.
        # An encrypted Matrix file likewise: its url's key and iv are the
        # Matrix EncryptedFile's, not an at-rest key, and the bytes on disk
        # are the plaintext only when they encrypt (AES-256-CTR) to the
        # ciphertext whose SHA-256 the url names (mxc_plain).
        # An aes-256-cbc file (aescbc://) likewise: it was kept only once a
        # hash its share advertised matched it, and is a plaintext when that
        # hash still does.
        if {[string match -nocase mtproto:* $url] || [is_mxc_keyed_url $url]
                || [is_aescbc_url $url]} {
            set data [read_file $full]
            # Only a plaintext: one of the reference's plaintext size. A
            # sealed file whose key row is gone is ciphertext of another
            # size (the tag), and sealing it again would lose it: left.
            if {[is_mxc_keyed_url $url]} {
                if {![mxc_plain $url $data]} {
                    unset data
                    jlog warn "attachment seal: a Matrix file is no plaintext and has no key: left"
                    return
                }
            } elseif {[is_aescbc_url $url]} {
                if {[$self AnyHashVerdict $url $data] ne "ok"} {
                    unset data
                    jlog warn "attachment seal: an aes-256-cbc file is no plaintext and has no key: left"
                    return
                }
            } elseif {![catch {$client mtproto PlainSize $url} want] && $want ne ""
                    && [string length $data] != $want} {
                unset data
                jlog warn "attachment seal: an MTProto secret chat's file is no plaintext and has no key: left"
                return
            }
            set theirs [$self SealedByAnother $hash $data {}]
            if {$theirs ne {}} {
                $self StoreAttachKey $hash {*}$theirs
                $self ReadCacheDrop $hash
            } else {
                $self KeepMtproto $url $full $data
            }
            unset data
            return
        }
        set parsed [aesgcm_parse $url]
        if {$parsed eq ""} return
        lassign $parsed - iv key
        set data [read_file $full]
        set row [list $iv $key]
        set sealedNow 0
        if {[catch {::tacky::omemo::media_decrypt $key $iv $data}]} {
            set theirs [$self SealedByAnother $hash $data $row]
            if {$theirs ne {}} {
                set row $theirs
            } else {
                write_file_atomic $full [::tacky::omemo::media_encrypt_with $key $iv $data]
                set sealedNow 1
            }
        }
        unset data
        $self StoreAttachKey $hash {*}$row
        # Verified (MEDIA.md, Attachment.verified): a file whose GCM tag just
        # held was checked. A plaintext one with no record at all is from
        # before the record existed -- an alpha1 keep-decrypted download,
        # whose tag was checked when it landed -- and counts as checked too;
        # one recorded unchecked (an Unseal that could not judge its bytes)
        # stays so.
        if {!$sealedNow || [$self VerifiedRecord $hash] eq ""} {
            $self RecordVerified $hash 1
        }
        $self ReadCacheDrop $hash
    }

    # An MTProto secret chat's plaintext kept at $full as the mode says: on
    # the fly sealed under AES-256-GCM with a fresh key and iv; keeping
    # decrypted, plaintext. The sealed bytes are written beside it first
    # ($full.seal.part), then the key recorded, then the file put in place:
    # a write that fails records nothing, and what a crash cut between the
    # last two is finished at the file's next access (FinishSeal).
    method KeepMtproto {url full plain} {
        set hash [$self UrlHash $url]
        $self ReadCacheDrop $hash
        if {![$self OnTheFly]} {
            $self DropAttachKey $hash
            write_file_atomic $full $plain
            return
        }
        set key [::tacky::crypto::random 32]
        set iv [::tacky::crypto::random 12]
        write_file_atomic $full.seal.part [::tacky::omemo::media_encrypt_with $key $iv $plain]
        $self StoreAttachKey $hash $iv $key
        file rename -force -- $full.seal.part $full
    }

    # The seal of the file at $full (KeepMtproto) that ended between its key
    # row and its rename: put in place now. With no row here the sealed copy
    # is another account's to finish; a file another account has sealed
    # since is taken with that account's row.
    method FinishSeal {hash full} {
        if {![file isfile $full.seal.part] || [$self AttachKeyRow $hash] eq {}} return
        set theirs [if {[file isfile $full]} {$self SealedByAnother $hash [read_file $full] {}}]
        if {$theirs ne {}} {
            $self StoreAttachKey $hash {*}$theirs
            file delete -- $full.seal.part
        } else {
            file rename -force -- $full.seal.part $full
        }
        $self ReadCacheDrop $hash
    }

    # Another account's key row for $hash that opens $data, or {}.
    method SealedByAnother {hash data urlRow} {
        foreach {jid theirs} [$self OtherAccountRows $hash] {
            if {$theirs eq $urlRow || [llength $theirs] != 2} continue
            lassign $theirs iv key
            if {![catch {::tacky::omemo::media_decrypt $key $iv $data}]} { return $theirs }
        }
        return {}
    }

    # The other accounts' key rows for $hash, {jid {iv key} ...} (backend's
    # attachKeyRows); none when this client has no backend.
    method OtherAccountRows {hash} {
        set backend [$client cget -owner]
        if {$backend eq "" || [catch {$backend attachKeyRows $hash [$client AccountKey]} rows]} {
            return {}
        }
        return $rows
    }

    # Decrypt a ciphertext cached file in place and drop its key row. Files
    # are shared across the install's accounts under one hash, so the other
    # accounts' rows that were this one lose it too (backend's attachKeyDrop):
    # they would no longer open the file. Another account may also have
    # unsealed this file already (one with no client built when it did, in
    # a store this backend could not reach): an aesgcm:// file that does not
    # decrypt under its url's own key, which sealed it, may be that
    # plaintext. A corrupt or truncated ciphertext fails the same way, so
    # the bytes are judged by the hashes the url's shares advertised: a
    # mismatch is an error and the row stays; a match is the plaintext,
    # verified; with nothing to judge them by they are taken as plaintext
    # but no longer verified, so a host does not vouch for them. Any other
    # failure is an error.
    method Unseal {hash full row url} {
        lassign $row iv key
        set ct [read_file $full]
        if {[catch {::tacky::omemo::media_decrypt $key $iv $ct} plain]} {
            set parsed [expr {[is_aesgcm_url $url] ? [aesgcm_parse $url] : ""}]
            if {$parsed eq "" || [lindex $parsed 1] ne $iv || [lindex $parsed 2] ne $key} {
                error $plain
            }
            set verdict [$self AnyHashVerdict $url $ct]
            if {$verdict eq "mismatch"} {
                error "does not decrypt and does not match its advertised hash"
            }
            if {$verdict eq "ok"} {
                $self RecordVerified $hash 1
            } else {
                $self RecordUnchecked $hash
            }
        } else {
            write_file_atomic $full $plain
            set backend [$client cget -owner]
            if {$backend ne ""} {
                catch {$backend attachKeyDrop $hash $row [jid bare [$client cget -jid]]}
            }
        }
        unset ct plain
        $self DropAttachKey $hash
        $self ReadCacheDrop $hash
    }

    # backend relays an installation setting's change here (tacky/xmpp/client/client.tcl,
    # SettingChanged); only the at-rest switch matters.
    method OnSetting {key value} {
        if {$key ne "keep_attachments_decrypted"} return
        if {[catch {$self Sweep} err]} {
            jlog inform "attachment sweep: [log_redact $err]"
        }
    }

    # Bring every cached OMEMO file of this account in line with the mode:
    # on the fly seals what has no key row (and records it, the flag
    # SealOnce reads); keeping decrypted unseals what has one (and clears
    # the flag). A file that cannot be settled now is left to Settle.
    #
    # The walk runs in steps on the event loop (SweepStep), a few files at a
    # time: a large cache sealed or unsealed in one go would block the
    # client's construction at the first start after an upgrade, or the `setting set`
    # that flipped the mode (an ANR, or an OOM, on a phone). The flag is
    # cleared when a walk starts and set only when a sealing walk has been
    # through every file, so a process killed half way walks again on its
    # next start. A file asked for meanwhile is settled on access (Settle).
    method Sweep {} {
        $self SweepStart [expr {[$self OnTheFly] ? "seal" : "unseal"}]
    }

    # Seal every cached OMEMO file of this account still plaintext, once:
    # the module-state flag `file sealed` says it was done, so a start does
    # not walk the history again. Keeping decrypted nothing is sealed and
    # the flag is cleared, so the first start back on the fly looks again.
    method SealOnce {} {
        set acc [$client account_id]
        set store [$client store]
        set done [expr {![catch {$store module_get_text $acc file sealed} v] && $v eq "1"}]
        if {![$self OnTheFly]} {
            if {$done} {
                $store commit [list [::tacky::core::storage::op_module_delete $acc file sealed]]
            }
            # An unsealing walk a restart cut short (the setting turned on,
            # the process gone before the last file): the key rows left say
            # what it had still to do, and it walks again.
            if {[llength [$store module_prefix $acc attachment_key]]} {
                $self SweepStart unseal
            }
            return
        }
        if {$done} return
        $self SweepStart seal
    }

    variable SweepJob ""      ;# the `after` of the next SweepStep, or ""
    variable SweepMode ""     ;# seal | unseal while a walk runs, else ""
    variable SweepQueue {}    ;# {hash url ...} the walk's entries
    variable SweepAt 0        ;# index in SweepQueue of the next hash
    variable SweepFiles {}    ;# hash -> its files, listed once by the first step
    variable SweepListed 0    ;# whether SweepFiles holds that listing
    variable SweepCount 0     ;# files settled by this walk
    variable SweepTotal 0     ;# entries the walk began with
    variable SweepDone 0      ;# entries walked so far
    typevariable SWEEP_STEP_FILES 4
    typevariable SWEEP_STEP_BYTES 33554432
    # Entries looked at per step, settled or not: a history of thousands of
    # shares whose files are gone or sealed already otherwise ran whole in
    # one turn of the event loop (a store read per sealed one).
    typevariable SWEEP_STEP_ENTRIES 256

    # Start a walk in $mode, replacing one in progress.
    method SweepStart {mode} {
        $self SweepCancel
        set acc [$client account_id]
        set store [$client store]
        $store commit [list [::tacky::core::storage::op_module_delete $acc file sealed]]
        set queue {}
        if {$mode eq "seal"} {
            # Sealing reaches only a file the directory lists (SweepFile):
            # listed first, so with none cached the history -- every row
            # of the account, read at each start until a walk completes --
            # is not read.
            set SweepFiles [$self AttachListing]
            set SweepListed 1
            if {[dict size $SweepFiles]} { set queue [$self OmemoUrls] }
        } else {
            set urls [$self OmemoUrls]
            foreach {hash -} [$store module_prefix $acc attachment_key] {
                lappend queue $hash [dict getdef $urls $hash ""]
            }
        }
        set SweepMode $mode
        set SweepQueue $queue
        set SweepAt 0
        set SweepCount 0
        set SweepTotal [expr {[llength $queue] / 2}]
        set SweepDone 0
        set SweepJob [tacky::clock after idle [mymethod SweepStep]]
    }

    # Where the walk stands, for a host that shows it (file <Sweep>, since
    # 1.2.0): told after every step, the last one with `done` equal to
    # `total`.
    method EmitSweep {} {
        $client emit file <Sweep> -mode $SweepMode -done $SweepDone -total $SweepTotal
    }

    method SweepCancel {} {
        if {$SweepJob ne ""} { tacky::clock after cancel $SweepJob }
        set SweepJob ""
        set SweepMode ""
        set SweepQueue {}
        set SweepAt 0
        set SweepFiles {}
        set SweepListed 0
    }

    # Whether a walk is still running (a test seam, and the host's patience).
    method Sweeping {} { expr {$SweepMode ne ""} }

    # One step of the walk: up to SWEEP_STEP_FILES files or about
    # SWEEP_STEP_BYTES of them, then the next step after the events that
    # queued meanwhile.
    method SweepStep {} {
        set SweepJob ""
        if {$SweepMode eq ""} return
        # The mode changed with no relay to this module: that walk is moot.
        if {($SweepMode eq "seal") != [$self OnTheFly]} {
            $self SweepCancel
            return
        }
        set files 0
        set bytes 0
        set seen 0
        # The queue's length is read at every turn, not once: a Seal or an
        # Unseal can cancel the walk or start another (SweepCancel,
        # SweepStart), which empties or replaces the queue and unlists it.
        while {$SweepAt < [llength $SweepQueue] && $files < $SWEEP_STEP_FILES
                && $bytes < $SWEEP_STEP_BYTES && $seen < $SWEEP_STEP_ENTRIES} {
            if {!$SweepListed} {
                set SweepFiles [$self AttachListing]
                set SweepListed 1
            }
            # An index, not a pop: popping copied the rest of the queue per
            # entry.
            set hash [lindex $SweepQueue $SweepAt]
            set url [lindex $SweepQueue $SweepAt+1]
            incr SweepAt 2
            incr SweepDone
            incr seen
            set full [$self SweepFile $hash]
            if {$full eq ""} {
                # Unsealing, a key row whose file is gone keys nothing: a
                # new download keeping decrypted lands plaintext. Dropped,
                # or every start would walk it again (SealOnce).
                if {$SweepMode eq "unseal"} { catch {$self DropAttachKey $hash} }
                continue
            }
            if {[catch {$self FinishSeal $hash $full} err]} {
                jlog inform "attachment seal: [log_redact $err]"
            }
            set row [$self AttachKeyRow $hash]
            if {$SweepMode eq "seal"} {
                if {$row ne {}} continue
                incr files
                catch {incr bytes [file size $full]}
                if {[catch {$self Seal $hash $full $url} err]} {
                    jlog inform "attachment seal: [log_redact $err]"
                } else {
                    incr SweepCount
                }
            } else {
                if {$row eq {}} continue
                incr files
                catch {incr bytes [file size $full]}
                if {[catch {$self Unseal $hash $full $row $url} err]} {
                    jlog inform "attachment unseal: [log_redact $err]"
                } else {
                    incr SweepCount
                }
            }
        }
        # A Seal or an Unseal cancelled the walk, or started another, whose
        # step is queued already: nothing more of this one.
        if {$SweepMode eq "" || $SweepJob ne ""} return
        $self EmitSweep
        if {$SweepAt < [llength $SweepQueue]} {
            set SweepJob [tacky::clock after idle [mymethod SweepStep]]
            return
        }
        set mode $SweepMode
        set n $SweepCount
        $self SweepCancel
        if {$mode eq "seal"} {
            [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] file sealed 1]]
            if {$n} { jlog inform "sealed $n plaintext OMEMO attachment(s) at rest" }
        } elseif {$n} {
            jlog inform "unsealed $n OMEMO attachment(s) at rest"
        }
    }

    # hash -> url for every aesgcm:// attachment in this account's history,
    # read from the attachments column alone.
    method OmemoUrls {} {
        set out [dict create]
        foreach atts [$client message messagestore omemoAttachmentLists] {
            foreach att $atts {
                if {![dict exists $att url]} continue
                set url [dict get $att url]
                if {[is_media_key_url $url] || [string match -nocase mtproto:* $url]
                        || [is_mxc_keyed_url $url]} {
                    dict set out [$self UrlHash $url] $url
                }
            }
        }
        return $out
    }

    # The attachments directory read once, as CachedFile would find each
    # hash's file in it: hash -> its names, the bare hash first.
    method AttachListing {} {
        set dir [file join [$self Root -data-dir] attachments]
        set out [dict create]
        foreach f [glob -nocomplain -directory $dir -- *] {
            set tail [file tail $f]
            set dot [string first . $tail]
            if {$dot < 0} {
                dict set out $tail [linsert [dict getdef $out $tail {}] 0 $f]
            } else {
                dict lappend out [string range $tail 0 $dot-1] $f
            }
        }
        return $out
    }

    # CachedFile for the walk, from its listing rather than a directory read
    # per entry (thousands of entries times thousands of files). A listed
    # file is checked still there. A hash with no file listed has none,
    # sealing: a file landing during the walk lands under the mode the walk
    # serves (p2p_land, the downloads ask OnTheFly then) and a flip of the
    # mode ends the walk. Unsealing, a miss drops the key row, so it is
    # looked up on disk again first.
    method SweepFile {hash} {
        if {![dict exists $SweepFiles $hash]} {
            if {$SweepMode eq "unseal"} { return [$self CachedFile $hash] }
            return ""
        }
        foreach f [dict get $SweepFiles $hash] {
            if {[string match *.part $f] || [string match *.dec $f]} continue
            if {[file isfile $f]} { return $f }
        }
        return [$self CachedFile $hash]
    }

    # The cached file for a hash, whatever its extension, or "".
    method CachedFile {hash} {
        set dir [file join [$self Root -data-dir] attachments]
        foreach f [glob -nocomplain -directory $dir -- $hash $hash.*] {
            if {[string match *.part $f] || [string match *.dec $f]} continue
            if {[file isfile $f]} { return $f }
        }
        return ""
    }

    # What is on disk for a source, without a transfer and without
    # fetching anything: {hash H downloaded 0|1 localpath P encrypted 0|1}.
    tackymethod describe {args} {
        array set opts {-url "" -path ""}
        array set opts $args
        set srcKey [$self SourceKey $opts(-url) $opts(-path)]
        set hash [$self UrlHash $srcKey]
        set out [dict create hash $hash downloaded 0 \
            localpath "" encrypted 0 verified 0]
        if {$opts(-path) ne "" && [file isfile $opts(-path)]} {
            dict set out downloaded 1
            dict set out localpath $opts(-path)
            dict set out verified 1
            return $out
        }
        if {![is_cached_attachment_url $srcKey]} { return $out }
        set full [$self AttachPath $srcKey $hash]
        if {![file isfile $full]} { return $out }
        $self Settle $full $srcKey
        set row [$self AttachKeyRow $hash]
        dict set out downloaded 1
        dict set out verified [$self Verified $hash]
        if {$row eq {}} {
            dict set out localpath $full
        } else {
            dict set out encrypted 1
        }
        return $out
    }

    # The plaintext size of a source on disk, read off the file without
    # reading it (a sealed one's ciphertext less its 16-byte GCM tag), -1
    # when nothing is on disk: what a reader with a bound checks before
    # `read` (webxdc.tcl's archive).
    method PlainSize {url path} {
        if {$path ne "" && [file isfile $path]} { return [file size $path] }
        set srcKey [$self SourceKey $url $path]
        if {![is_cached_attachment_url $srcKey]} { return -1 }
        set hash [$self UrlHash $srcKey]
        set full [$self AttachPath $srcKey $hash]
        if {![file isfile $full]} { return -1 }
        $self Settle $full $srcKey
        set n [file size $full]
        if {[$self AttachKeyRow $hash] ne {}} { set n [expr {max(0, $n - 16)}] }
        return $n
    }

    # The plaintext bytes of a source on disk (our own file, a plain cached
    # copy, or a ciphertext one decrypted in memory and kept in the read
    # cache, so a player pulling ranges pays one decrypt). Errors when
    # nothing is on disk. -offset/-length take a slice.
    tackymethod read {args} {
        array set opts {-url "" -path "" -offset 0 -length -1}
        array set opts $args
        set off $opts(-offset)
        if {![string is integer -strict $off] || $off < 0} { set off 0 }
        set len -1
        if {[string is integer -strict $opts(-length)] && $opts(-length) >= 0} {
            set len $opts(-length)
        }
        return [$self ReadPlain $opts(-url) $opts(-path) $off $len]
    }

    # The plaintext of a source from byte $off, $len bytes of it (-1: to the
    # end). A plaintext file is read from the offset alone: a player pulling
    # a 200 MB video in 1 MiB ranges read the whole file per range before
    # (40 GB). A sealed one is decrypted whole, as the GCM tag covers it all,
    # and sliced from the read cache.
    method ReadPlain {url path {off 0} {len -1}} {
        if {$path ne "" && [file isfile $path]} {
            return [read_file_range $path $off $len]
        }
        set srcKey [$self SourceKey $url $path]
        set hash [$self UrlHash $srcKey]
        set full [$self AttachPath $srcKey $hash]
        if {![is_cached_attachment_url $srcKey] || ![file isfile $full]} {
            error "file is not on disk"
        }
        $self Settle $full $srcKey
        set row [$self AttachKeyRow $hash]
        if {$row eq {}} { return [read_file_range $full $off $len] }
        if {[info exists ReadCache($hash)]} {
            set ReadOrder [lsearch -all -inline -exact -not $ReadOrder $hash]
            lappend ReadOrder $hash
            return [bytes_range $ReadCache($hash) $off $len]
        }
        lassign $row iv key
        set bytes [::tacky::omemo::media_decrypt $key $iv [read_file $full]]
        $self ReadCachePut $hash $bytes
        return [bytes_range $bytes $off $len]
    }

    # The read cache: an LRU of decrypted files bounded by bytes and count.
    # A file larger than the whole cache is answered and not kept.
    method ReadCachePut {hash bytes} {
        set n [string length $bytes]
        if {$n > $FILE_READ_CACHE_BYTES} return
        while {[llength $ReadOrder] && ($ReadBytes + $n > $FILE_READ_CACHE_BYTES
                || [llength $ReadOrder] >= $FILE_READ_CACHE_COUNT)} {
            $self ReadCacheDrop [lindex $ReadOrder 0]
        }
        set ReadCache($hash) $bytes
        lappend ReadOrder $hash
        incr ReadBytes $n
    }

    method ReadCacheDrop {hash} {
        if {![info exists ReadCache($hash)]} return
        incr ReadBytes -[string length $ReadCache($hash)]
        unset ReadCache($hash)
        set ReadOrder [lsearch -all -inline -exact -not $ReadOrder $hash]
    }

    # The cached hashes, least recently read first (tests).
    method ReadOrderList {} { return $ReadOrder }

    method ReadCacheClear {} {
        array unset ReadCache
        array set ReadCache {}
        set ReadOrder {}
        set ReadBytes 0
    }

    # The plaintext of a source written to a path the user chose (Save as);
    # overwrites. Answers `ok`; a source not on disk is an error.
    # The plaintext written to -to as ReadPlain reads it, but a piece at a
    # time: a plain file copied, a sealed one decrypted as it is read
    # (media_decrypt_file), so a file of hundreds of megabytes is never held
    # whole. Through a .part and a rename, as write_file_atomic.
    tackymethod export {args} {
        array set opts {-url "" -path "" -to ""}
        array set opts $args
        if {$opts(-to) eq ""} { error "file export: -to is required" }
        set to $opts(-to)
        file mkdir [file dirname $to]
        if {$opts(-path) ne "" && [file isfile $opts(-path)]} {
            copy_file_atomic $opts(-path) $to
            user_file_mode $to
            return ok
        }
        set srcKey [$self SourceKey $opts(-url) $opts(-path)]
        set hash [$self UrlHash $srcKey]
        set full [$self AttachPath $srcKey $hash]
        if {![is_cached_attachment_url $srcKey] || ![file isfile $full]} {
            error "file is not on disk"
        }
        $self Settle $full $srcKey
        set row [$self AttachKeyRow $hash]
        if {$row eq {}} {
            copy_file_atomic $full $to
        } else {
            lassign $row iv key
            ::tacky::omemo::media_decrypt_file $key $iv $full $to
        }
        user_file_mode $to
        return ok
    }

    # A plaintext scratch copy of a source, for an external application
    # only (a view goes through the media server). Our own file or a plain
    # cached copy is answered as it is; a ciphertext one is decrypted into
    # the scratch root, which the module's destructor removes.
    tackymethod plain_copy {args} {
        array set opts {-url "" -path ""}
        array set opts $args
        if {$opts(-path) ne "" && [file isfile $opts(-path)]} { return $opts(-path) }
        set srcKey [$self SourceKey $opts(-url) $opts(-path)]
        set full [$self AttachPath $srcKey]
        if {![is_cached_attachment_url $srcKey] || ![file isfile $full]} {
            error "file is not on disk"
        }
        return [$self PlainPath $full]
    }

    # The transit key of an OMEMO attachment, {iv key} as bytes, or {} when
    # none is recorded. Kept as module state under the file's hash; the two
    # binary values ride as base64 inside one text value.
    method AttachKeyRow {hash} {
        set text [[$client store] module_get_text [$client account_id] attachment_key $hash]
        if {$text eq ""} { return {} }
        lassign $text ivB64 keyB64
        return [list [binary decode base64 $ivB64] [binary decode base64 $keyB64]]
    }

    method StoreAttachKey {hash iv key} {
        [$client store] commit [list [::tacky::core::storage::op_module_put_text [$client account_id] \
            attachment_key $hash \
            [list [binary encode base64 $iv] [binary encode base64 $key]]]]
    }

    method DropAttachKey {hash} {
        [$client store] commit [list [::tacky::core::storage::op_module_delete [$client account_id] \
            attachment_key $hash]]
    }

    # Whether the cached file under $hash had its bytes checked when it
    # was kept (the <Update> -verified flag's record): module state beside
    # the key row, `1` when checked, absent when not.
    method Verified {hash} {
        if {[catch {[$client store] module_get_text [$client account_id] \
                attachment_verified $hash} text]} { return 0 }
        return [expr {$text eq "1"}]
    }

    # The record itself: 1 checked, 0 recorded as unchecked (RecordUnchecked),
    # "" for none, as every file kept before alpha2 has.
    method VerifiedRecord {hash} {
        if {[catch {[$client store] module_get_text [$client account_id] \
                attachment_verified $hash} text]} { return "" }
        return $text
    }

    # Unchecked, and recorded so: a later Seal does not take the file for
    # one from before the record existed.
    method RecordUnchecked {hash} {
        [$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] attachment_verified $hash 0]]
    }

    method RecordVerified {hash verified} {
        [$client store] commit [list [expr {$verified
            ? [::tacky::core::storage::op_module_put_text [$client account_id] attachment_verified $hash 1]
            : [::tacky::core::storage::op_module_delete [$client account_id] attachment_verified $hash]}]]
    }

    # RAM-backed scratch location when available: /dev/shm is guaranteed
    # tmpfs on Linux; falls back to cache-dir elsewhere (Windows/macOS, or
    # any /dev/shm-less sandbox), a directory of each client's own there,
    # since every account shares the cache dir. 0700 so no other local user
    # can read it; destructor-cleaned so nothing outlives the session, and
    # what a process that died left under the cache dir goes with the next
    # one's first use.
    variable ScratchDir ""
    typevariable SHM /dev/shm
    # The directories this process has under the cache dir.
    typevariable Scratches {}

    method ScratchRoot {} {
        if {$ScratchDir ne ""} { return $ScratchDir }
        if {[file isdirectory $SHM] && [file writable $SHM]} {
            set dir [file join $SHM "tacky-attach-[pid]-[clock clicks]"]
            if {![catch {
                file mkdir $dir
                file attributes $dir -permissions 0700
            }]} {
                set ScratchDir $dir
                return $ScratchDir
            }
        }
        set plain [file join [$self Root -cache-dir] attachments plain]
        foreach f [glob -nocomplain -directory $plain -- *] {
            if {$f ni $Scratches} { catch {file delete -force -- $f} }
        }
        set ScratchDir [file join $plain [pid]-[clock clicks]]
        file mkdir $ScratchDir
        lappend Scratches $ScratchDir
        catch {file attributes $ScratchDir -permissions 0700}
        return $ScratchDir
    }

    # $full decrypted into a scratch copy (see ScratchRoot) for an external
    # application to read (`plain_copy`; a view never comes here) - a no-op
    # returning $full unchanged for a file with no recorded key (a plain
    # share, or one kept plain by the setting). Attachments are immutable,
    # so an existing scratch copy is reused.
    method PlainPath {full} {
        set hash [file rootname [file tail $full]]
        set row [$self AttachKeyRow $hash]
        if {$row eq {}} { return $full }
        lassign $row iv key
        set scratch [file join [$self ScratchRoot] [file tail $full]]
        if {![file isfile $scratch]} {
            ::tacky::omemo::media_decrypt_file $key $iv $full $scratch
        }
        return $scratch
    }

    # Guarded: [file join "" x] is relative, so an unset root would write
    # into the process cwd.
    method Root {opt} {
        set d [$client cget $opt]
        if {$d eq ""} { error "tacky_client $opt is not set" }
        return $d
    }

    method UrlHash {url} {
        return [attachment_url_hash $url]
    }

    method AttachPath {url {hash ""}} {
        if {$hash eq ""} { set hash [$self UrlHash $url] }
        set ext [file extension [attachment_basename $url]]
        return [file join [$self Root -data-dir] attachments $hash$ext]
    }

    # --- Upload (XEP-0363) ----------------------------------------------

    method upload {args} { $self Upload 0 {*}$args }

    # matrix.tcl's upload of a ciphertext it made (a Megolm or Matrix
    # EncryptedFile, the key kept apart): the PUT goes as a sealed transfer
    # (transfer.tcl -sealed), which a host that moves no other file (the
    # browser worker's, -transfer-sealed) moves. Not a host's method: what a
    # host uploads is its own business.
    method UploadSealed {args} { $self Upload 1 {*}$args }

    # The host's bytes of upload $id written to a fresh file under the
    # cache dir: its path, or an error with nothing left behind (a failed
    # mkdir, open or write deletes what it made).
    method StageData {id data} {
        set path [file join [$self Root -cache-dir] attachments upload \
            "[tacky::clock microseconds]-[string map {: _ / _} $id].data"]
        if {[catch {
            file mkdir [file dirname $path]
            set fd [open $path wb]
            try { puts -nonewline $fd $data } finally { close $fd }
        } err]} {
            catch {file delete -- $path}
            error $err
        }
        return $path
    }

    # What a dead process left, deleted when older than STAGE_STALE_S, at
    # most STAGE_SWEEP_MAX of a kind looked at, never an error (no directory
    # yet is nothing to sweep): staged copies (StageData), and beside the
    # kept files the scratch files of a write (PartFor) and the opened copy
    # of a download that was not put in place yet (OnDownloaded; up to 1.4.6
    # it was HASH.EXT.plain). They hold a file in the clear.
    method SweepStaged {} {
        set before [expr {[tacky::clock seconds] - $STAGE_STALE_S}]
        foreach {root sub names} {
            -cache-dir upload *.data
            -data-dir  ""     {*.*.plain *.plain.part *.[0-9]*-[0-9]*.part}
        } {
            catch {
                set dir [file join [$self Root $root] attachments {*}$sub]
                foreach f [lrange [glob -nocomplain -types f -directory $dir {*}$names] 0 $STAGE_SWEEP_MAX-1] {
                    if {![catch {file mtime $f} m] && $m < $before} {
                        catch {file delete -- $f}
                    }
                }
            }
        }
    }

    method Upload {sealed args} {
        array set opts {-id "" -path "" -name "" -command "" -onerror "" -encrypt 0 -peer ""
            -hide "" -data ""}
        array set opts $args
        $self DropPersonal upload opts
        set id $opts(-id)
        set path $opts(-path)
        set cmd $opts(-command)

        set id [$self NewTransfer upload "" $id]
        # -data (since 1.4.0): the bytes from a host that keeps them itself
        # (the browser build's page), staged as a file under the cache dir
        # for the way a path goes, at most UPLOAD_DATA_MAX bytes, and
        # deleted when the upload ends (Terminal).
        if {$path eq "" && $opts(-data) ne ""} {
            set n [string length $opts(-data)]
            if {$n > $UPLOAD_DATA_MAX} {
                $self AddWaiter $id $cmd $opts(-onerror)
                $self Terminal $id failed "data too large ($n > $UPLOAD_DATA_MAX)"
                return
            }
            if {[catch {$self StageData $id $opts(-data)} path]} {
                $self AddWaiter $id $cmd $opts(-onerror)
                $self Terminal $id failed "data not staged: $path"
                return
            }
            dict set Transfers($id) stagefile $path
            if {$opts(-name) eq ""} { set opts(-name) upload.bin }
        }
        dict set Transfers($id) sealed $sealed
        # -onerror hears why a failed upload failed (Terminal's words);
        # without it -command hears "".
        $self AddWaiter $id $cmd $opts(-onerror)
        # Named on every <Update>, the failure below's included: a host
        # tells by it which of its files is gone.
        dict set Transfers($id) localpath $path
        # -hide: how much of an encrypted file's name and
        # type its slot hides (upload_hidden_slot): 1 both, `name` the name
        # alone (the extension and the type kept), 0 nothing; unset is 1.
        # `message` says which (UploadHide).
        set hide [string tolower $opts(-hide)]
        if {$hide eq ""} {
            set hide 1
        } elseif {$hide ne "name"} {
            set hide [expr {[string is true -strict $hide] ? 1 : 0}]
        }
        dict set Transfers($id) hide $hide

        if {![file isfile $path] || ![file readable $path]} {
            $self Terminal $id failed "file not readable"
            return
        }
        # Nothing to share: a host that lost the bytes on the way (an empty
        # file handed over by its bridge) learns it here, not from the peer.
        if {[file size $path] == 0} {
            $self Terminal $id failed "file is empty"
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
        if {[$self AtGateway $opts(-peer)]} {
            dict set Transfers($id) total [file size $path]
            dict set Transfers($id) encrypt 0
            dict set Transfers($id) phase xmpp
            $self Watch $id
            $self EmitUpdate $id
            set serial [dict get $Transfers($id) serial]
            $self GatewayService $opts(-peer) [mymethod OnGatewayForUpload $id $serial \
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
            $self Terminal $id failed "file not readable"
            return
        }
        set size [expr {[file size $path] + ($encrypt ? 16 : 0)}]
        dict set Transfers($id) total $size
        dict set Transfers($id) encrypt $encrypt
        # Discovery and the slot IQ under the same watch (paused while the
        # stream is down: OnInterrupted); the PUT re-arms it.
        dict set Transfers($id) phase xmpp
        $self Watch $id
        $self EmitUpdate $id
        $self DiscoverService [mymethod OnServiceForUpload $id \
            [dict get $Transfers($id) serial] $path $size $name $mime]
    }

    # The gateway's answer for upload $id: its service and limit, or ""
    # for none, then the account's own service.
    method OnGatewayForUpload {id serial path name mime encrypt service max} {
        if {![$self Current $id $serial]} return
        if {$service eq ""} {
            $self UploadOwn $id $path $name $mime $encrypt
            return
        }
        if {![file isfile $path] || ![file readable $path]} {
            $self Terminal $id failed "file not readable"
            return
        }
        set size [file size $path]
        if {$max > 0 && $size > $max} {
            $self Terminal $id failed "file exceeds gateway limit ($size > $max)"
            return
        }
        dict set Transfers($id) gateway $service
        # What the account's own service takes if the PUT to the gateway
        # fails (GatewayPutFailed): the file as the caller asked for it.
        dict set Transfers($id) gwfallback [list $path $name $mime $encrypt]
        $self RequestSlot $service $name $size $mime \
            [mymethod OnGatewaySlot $id $serial $path $name $mime $encrypt $service]
    }

    # A gateway that gives no slot (it refused, or its answer was no
    # https slot) sends the file to the account's own service instead, as
    # if the gateway had none. Its <file-too-large/> is the end (R1-24 of
    # the gateway review): the recipient's network takes no file that
    # big, and one sent through our own service would only bounce when the
    # gateway fetched it.
    method OnGatewaySlot {id serial path name mime encrypt service slot} {
        if {![$self Current $id $serial]} return
        lassign $slot putUrl getUrl headers why
        set tooLarge [$self GatewayTooLarge $why [dict get $Transfers($id) total]]
        if {$tooLarge ne ""} {
            $self Terminal $id failed $tooLarge
            return
        }
        if {$putUrl eq "" || $getUrl eq ""} {
            jlog inform "upload $id: $service at its gateway gave no slot ([if {$why ne ""} {string cat $why} else {string cat none}]); the account's own service instead"
            dict unset Transfers($id) gateway
            $self UploadOwn $id $path $name $mime $encrypt
            return
        }
        if {[$self Transfer cget -backend] eq "builtin"} {
            # Ours to dial: public-only unless the host is our server's.
            dict set Transfers($id) public [$self GatewayPutPublic $putUrl]
        } elseif {![$self GatewayPutHostOk $service $putUrl]} {
            jlog inform "upload $id: $service at its gateway gave a slot on [log_url $putUrl], a host of neither; the account's own service instead"
            dict unset Transfers($id) gateway
            dict unset Transfers($id) gwfallback
            $self UploadOwn $id $path $name $mime $encrypt
            return
        }
        $self OnSlotForUpload $id $serial $path $mime $slot
    }

    # Whether the PUT into a gateway's slot at $putUrl is held to the
    # public internet (-public 1: https, no address of this device or a
    # private network, every redirect hop the same): always, unless its
    # host is the account's own server's (OwnHost), the one host trusted
    # with a private address. A name of the gateway's own is no such
    # trust: the gateway's DNS can resolve it to 127.0.0.1 or the LAN (the
    # TG5B review of 1.2.14, M1).
    method GatewayPutPublic {putUrl} {
        if {[attachment_url_host $putUrl] in $GatewayHostsForTest} { return 0 }
        expr {![$self OwnHost $putUrl]}
    }

    # Whether a gateway's slot may go to a PUT this module cannot hold to
    # the public internet: the
    # transfer backend, or a host that PUTs itself (`message upload_slot`).
    # Its host must be the gateway's domain or below, the registrable
    # domain the gateway's is under (telegram.example.org's links on
    # example.org: registrable_domain), or the account's own; never an IP
    # literal, which names no one's domain. A name check only: the
    # gateway's DNS still says where its names lead, which is why the
    # builtin backend PUTs every gateway slot public-only instead
    # (GatewayPutPublic).
    # GatewayHostsForTest: hosts taken as a gateway's in the integration
    # rig, whose stand-in gateway hands out the server's own slots on
    # 127.0.0.1 (never set outside a suite).
    typevariable GatewayHostsForTest {}
    method GatewayPutHostOk {service putUrl} {
        set host [attachment_url_host $putUrl]
        if {$host in $GatewayHostsForTest} { return 1 }
        if {[$self OwnHost $putUrl]} { return 1 }
        set dom [jid domain $service]
        if {[host_is_ip_literal $host] || [host_is_ip_literal $dom]} { return 0 }
        if {[host_within $host $dom]} { return 1 }
        set reg [registrable_domain $dom]
        expr {$reg ne "" && [host_within $host $reg]}
    }

    # A gateway's slot refusal $why (OnSlotResult's words) for a file of
    # $size bytes, when it is XEP-0363's <file-too-large/>: the words the
    # upload fails with, as the gateway's advertised limit says them
    # (`file exceeds gateway limit (SIZE > MAX)`, or with no limit given
    # `file exceeds gateway limit`); "" for any other refusal.
    method GatewayTooLarge {why size} {
        if {![string match "slot refused: file-too-large*" $why]} { return "" }
        if {[regexp {max-file-size=(\d+)} $why -> max]} {
            return "file exceeds gateway limit ($size > $max)"
        }
        return "file exceeds gateway limit"
    }

    # Whether $peer, a chat's JID, is a user or a room behind a gateway
    # the account is registered with: a localpart at a domain not the
    # account's own, that domain a roster item subscribed to (to or both),
    # as XEP-0100 registration leaves it. The roster alone, no network:
    # GatewayService asks the gateway what it serves.
    method AtGateway {peer} {
        if {$peer eq "" || [$client kind] ne "client"} { return 0 }
        if {[catch {list [jid username $peer] [jid domain $peer]} parts]} { return 0 }
        lassign $parts user dom
        if {$user eq "" || $dom eq ""} { return 0 }
        if {[string equal -nocase $dom [jid domain [$client cget -jid]]]} { return 0 }
        if {[catch {$client roster subscription -jid $dom} sub]} { return 0 }
        expr {$sub in {to both}}
    }

    # The upload service of $peer behind its gateway, as {*}$cmd JID MAX:
    # the peer's own bare JID (a room's JID for a room or its occupant)
    # when its disco#info lists XEP-0363, and its max-file-size (0 for
    # none said); "" 0 when it does not, or $peer is at no gateway we are
    # registered with (AtGateway). The gateway advertises uploads on its
    # users' and rooms' JIDs only, never on its own domain, so a client
    # looking for the server's upload service among the domain's items
    # never takes the gateway for it. The disco#info
    # is the session's shared answer (disco ask), asked once.
    #
    # The gateway's own domain must say it is one first (an identity of
    # category gateway in its disco#info):
    # a subscribed bare-domain item alone is any service the user ever
    # subscribed to, and its users' files are not to go up in the clear
    # because of it. Both answers are the session's shared ones (disco ask).
    method GatewayService {peer cmd} {
        if {![$self AtGateway $peer]} {
            {*}$cmd "" 0
            return
        }
        set dom [jid domain $peer]
        if {[catch {::tacky::disco::ask $client $dom [mymethod OnGatewayDomainInfo $peer $cmd]} err]} {
            jlog debug "upload: $dom not asked: $err"
            {*}$cmd "" 0
        }
    }

    method OnGatewayDomainInfo {peer cmd stanza} {
        if {[xsearch $stanza -get @type] ne "result"
                || "gateway" ni [xsearch $stanza query identity -gather @category]} {
            {*}$cmd "" 0
            return
        }
        set bare [jid bare $peer]
        if {[catch {::tacky::disco::ask $client $bare [mymethod OnGatewayInfo $bare $cmd]} err]} {
            jlog debug "upload: $bare not asked: $err"
            {*}$cmd "" 0
        }
    }

    method OnGatewayInfo {bare cmd stanza} {
        if {[xsearch $stanza -get @type] ne "result"
                || [llength [xsearch $stanza query feature @var $NS]] == 0} {
            {*}$cmd "" 0
            return
        }
        {*}$cmd $bare [$self ReadMaxFileSize $stanza]
    }

    # Encrypt $path to a temp ciphertext file under the cache dir. Returns
    # {ciphertextPath key iv}; Terminal cleans up the temp.
    # A piece at a time (media_encrypt_file), never the file whole; a fresh
    # key and iv for each file.
    method EncryptToTemp {path} {
        set key [::tacky::omemo::random 32]
        set iv [::tacky::omemo::random 12]
        set tmp [file join [$self Root -cache-dir] attachments upload \
            "[tacky::clock microseconds].enc"]
        ::tacky::omemo::media_encrypt_file $key $iv $path $tmp
        return [list $tmp $key $iv]
    }

    # The size check against the service's max-file-size is the quota,
    # checked here before any slot is asked: a file over it fails at once
    # with the two numbers, nothing sent.
    method OnServiceForUpload {id serial path size name mime serviceJid} {
        if {![$self Current $id $serial]} return
        set max $MaxFileSize
        if {$serviceJid eq ""} {
            $self Terminal $id failed [expr {$ProbeError ne ""
                ? "upload service discovery failed: $ProbeError"
                : "no upload service advertised by server"}]
            return
        }
        if {$max > 0 && $size > $max} {
            $self Terminal $id failed "file exceeds server limit ($size > $max)"
            return
        }
        set putPath $path
        if {[dict get $Transfers($id) encrypt]} {
            if {[catch {$self EncryptToTemp $path} enc]} {
                $self Terminal $id failed "encrypt: $enc"
                return
            }
            lassign $enc putPath key iv
            dict set Transfers($id) tmpfile $putPath
            dict set Transfers($id) mediakey $key
            dict set Transfers($id) mediaiv  $iv
            set size [file size $putPath]
            dict set Transfers($id) total $size
            # The watch armed before discovery ran on under the
            # encryption, which can take longer than its time (the TG5B
            # review of 1.2.14, L1): the slot IQ gets a fresh one.
            $self Watch $id
        }
        # The slot of an encrypted file names neither its name nor its
        # type (-hide 1): the server, and anyone who sees the
        # url, learns only that some file of this size went up; with -hide
        # `name` its kind too (the extension and the type).
        set hide [dict getdef $Transfers($id) hide 1]
        if {[dict get $Transfers($id) encrypt] && $hide ne "0"} {
            lassign [upload_hidden_slot $hide $name $mime] name mime
        }
        dict set Transfers($id) slotfor [list $serviceJid $name $size $mime $putPath]
        $self RequestSlot $serviceJid $name $size $mime \
            [mymethod OnSlotForUpload $id $serial $putPath $mime]
    }

    # A PUT answered 403 for a slot whose url had to escape the file's name (a
    # space, letters outside ASCII): MongooseIM (to 6.13.0) signs the name
    # escaped twice, so its S3 store refuses every such PUT, a photo named in
    # Cyrillic or "Screenshot 1.png" alike. One more slot is asked for, under
    # a name that needs no escaping, the extension kept; what the message
    # says of the file keeps its real name. 1 when that slot was asked for.
    method PlainNamePut {id why} {
        if {![dict exists $Transfers($id) slotfor] || [dict get $Transfers($id) abortstate] ne ""} { return 0 }
        lassign [dict get $Transfers($id) slotfor] serviceJid name size mime path
        if {![regexp {[^A-Za-z0-9._~-]} $name] || ![file isfile $path] || ![file readable $path]} { return 0 }
        jlog inform "upload $id: the PUT was refused ([log_redact $why]); once more under a name the url need not escape"
        dict unset Transfers($id) slotfor
        dict unset Transfers($id) puturl
        set tok [dict get $Transfers($id) httptoken]
        dict set Transfers($id) httptoken ""
        if {$tok ne ""} { catch {$self Transfer forget $tok} }
        dict set Transfers($id) lastfrac -1
        $self Watch $id
        $self RequestSlot $serviceJid [lindex [upload_hidden_slot name $name $mime] 0] $size $mime \
            [mymethod OnSlotForUpload $id [dict get $Transfers($id) serial] $path $mime]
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

    # The upload service as discovered this session, for a front end that
    # shows the limit: {upload J upload_max N discovered 0|1}.
    method services {args} {
        return [dict create upload $ServiceJid upload_max $MaxFileSize \
            discovered $Discovered]
    }

    method OnSlotForUpload {id serial path mime slot} {
        if {![$self Current $id $serial]} return
        lassign $slot putUrl getUrl headers why
        if {$putUrl eq "" || $getUrl eq ""} {
            $self Terminal $id failed [if {$why ne ""} {string cat $why} else {string cat "server returned no slot"}]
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
        dict set Transfers($id) puturl $putUrl
        dict set Transfers($id) phase put
        if {[catch {
            $self Watch $id
            set tok [$self Transfer request -method PUT -url $putUrl -file $path \
                -type $mime -headers $headers -timeout $BACKSTOP_MS \
                -progress [mymethod PutProgress $id $serial] \
                -redirect-allowed [list tacky_http_same_origin $putUrl] \
                -public [dict getdef $Transfers($id) public 0] \
                -sealed [dict getdef $Transfers($id) sealed 0] \
                -command [mymethod OnPutDone $id $serial $getUrl]]
            dict set Transfers($id) httptoken $tok
        } err]} {
            if {[$self GatewayPutFailed $id "PUT: $err"]} return
            $self Terminal $id failed "PUT: $err"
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
        if {![dict exists $Transfers($id) gwfallback]} { return 0 }
        if {[dict get $Transfers($id) abortstate] ne ""} { return 0 }
        lassign [dict get $Transfers($id) gwfallback] path name mime encrypt
        jlog inform "upload $id: the PUT to [dict get $Transfers($id) gateway] at its gateway failed ([log_redact $why]); the account's own service instead"
        dict unset Transfers($id) gwfallback
        dict unset Transfers($id) gateway
        dict unset Transfers($id) puturl
        dict unset Transfers($id) public
        set tok [dict get $Transfers($id) httptoken]
        dict set Transfers($id) httptoken ""
        if {$tok ne ""} { catch {$self Transfer forget $tok} }
        dict set Transfers($id) lastfrac -1
        if {![file isfile $path] || ![file readable $path]} {
            $self Terminal $id failed "file not readable"
            return 1
        }
        $self UploadOwn $id $path $name $mime $encrypt
        return 1
    }

    # The staged ciphertext of upload $id made again from its file, its new
    # key and iv recorded: the path, or "" when the file is gone too, the
    # transfer then failed "file not readable".
    method Restage {id} {
        set t $Transfers($id)
        set src [dict get $t localpath]
        if {![dict getdef $t encrypt 0] || ![file isfile $src] || ![file readable $src]} {
            $self Terminal $id failed "file not readable"
            return ""
        }
        if {[catch {$self EncryptToTemp $src} enc]} {
            $self Terminal $id failed "encrypt: $enc"
            return ""
        }
        lassign $enc tmp key iv
        jlog inform "upload $id: the staged copy was gone, staged again"
        dict set Transfers($id) tmpfile $tmp
        dict set Transfers($id) mediakey $key
        dict set Transfers($id) mediaiv $iv
        return $tmp
    }

    method PutProgress {id serial token current total} {
        if {![$self Current $id $serial]} return
        $self ProgressCb $id $token $current $total
    }

    method OnPutDone {id serial getUrl token result} {
        set st [dict get $result status]
        set nc [dict get $result code]
        if {![$self Current $id $serial]} return
        # The host backend cannot be told the redirect rule; the URL that
        # answered is its backstop: a PUT that ended on another origin did
        # not fill the slot it was given.
        set answered [dict getdef $result url ""]
        if {$answered ne "" && ![tacky_http_same_origin $answered [dict getdef $Transfers($id) puturl $answered]]} {
            $self Terminal $id failed "PUT redirected to another origin"
            return
        }
        if {$st eq "ok" && $nc >= 200 && $nc < 300} {
            set key [dict get $Transfers($id) mediakey]
            if {$key ne ""} {
                set getUrl [aesgcm_url $getUrl \
                    [dict get $Transfers($id) mediaiv] $key]
            }
            dict set Transfers($id) url $getUrl
            $self Terminal $id done
        } else {
            set why "PUT status=$st code=$nc"
            if {[dict exists $result error]} { append why " ([dict get $result error])" }
            if {$st eq "ok" && $nc == 403 && [$self PlainNamePut $id $why]} return
            if {[$self GatewayPutFailed $id $why]} return
            $self Terminal $id failed $why
        }
    }

    # --- Slot request (XEP-0363) ----------------------------------------

    # A slot, for a caller that will do the PUT itself.
    #
    # `upload` above is the whole transfer -- discover, slot, PUT, report --
    # and is what a host with a transfer backend wants. A browser is the other
    # case: it has no filesystem path to hand us and an HTTP client of its own,
    # better than any we could carry, so what it needs from here is only the
    # half that is XMPP. This is that half, and it is the same disco and the
    # same IQ; nothing about XEP-0363 is duplicated by having two doors onto
    # it.
    #
    # `-size` is the number of bytes that will actually be PUT, which for an
    # encrypted share is not the size of the file (see `message upload_slot`,
    # which is where that adjustment belongs because that is where the decision
    # to encrypt is taken).
    method slot {args} {
        array set opts {-name "" -size 0 -mime "" -command "" -onerror ""}
        array set opts $args
        $self DropPersonal slot opts
        set opts(-onerror) [tacky_onerror $client file slot $opts(-command) $opts(-onerror)]
        set name $opts(-name)
        if {$name eq ""} {
            $self SlotFailed $opts(-onerror) "a slot needs a filename"
            return
        }
        # Nothing to share, as `upload` says of an empty file: refused before
        # anything goes out, not left to the service (one grants it).
        if {$opts(-size) == 0} {
            $self SlotFailed $opts(-onerror) "file is empty"
            return
        }
        set mime $opts(-mime)
        if {$mime eq ""} { set mime [attachment_mime $name] }
        $self DiscoverService [mymethod OnServiceForSlot \
            $name $opts(-size) $mime $opts(-command) $opts(-onerror)]
    }

    # delete_upload -url U: the account's upload service takes a file of ours
    # off again (xsf/xeps pull request 1584: the uploader's bare address
    # alone may). U is the address the upload answered, an aesgcm:// one too:
    # what goes out is its https form without the fragment, which has the
    # key. Answers "" once it is gone, which it may have been already.
    method delete_upload {args} {
        array set opts {-url "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client file delete_upload $opts(-command) $opts(-onerror)]
        set url [regsub {#.*$} [string trim $opts(-url)] {}]
        regsub -nocase {^aesgcm://} $url https:// url
        if {![regexp -nocase {^https://[^/\s]+/\S} $url]} {
            $self DeleteFailed $opts(-onerror) "not the address of an upload"
            return
        }
        $self DiscoverService [mymethod OnServiceForDelete $url $opts(-command) $opts(-onerror)]
    }

    method OnServiceForDelete {url cmd ecb serviceJid} {
        if {$serviceJid eq "" || !$Deletes} {
            $self DeleteFailed $ecb "unsupported"
            return
        }
        $client iq request -type set -to $serviceJid \
            -payload [j delete -ns $NS_DELETE -url $url] \
            -command [mymethod OnUploadDeleted $cmd $ecb]
    }

    method OnUploadDeleted {cmd ecb stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set e [stanza_error $stanza]
            if {[dict get $e condition] ni {item-not-found gone}} {
                set text [string trim [regsub -all {\s+} [dict get $e text] " "]]
                $self DeleteFailed $ecb "delete refused: [dict get $e condition][if {$text ne ""} {string cat ": [string range $text 0 255]"}]"
                return
            }
        }
        if {$cmd ne ""} { {*}$cmd "" }
    }

    method DeleteFailed {ecb why} {
        if {$ecb eq ""} {
            jlog warn "upload delete: $why"
            return
        }
        {*}$ecb $why
    }

    method OnServiceForSlot {name size mime cmd ecb serviceJid} {
        if {$serviceJid eq ""} {
            $self SlotFailed $ecb "no upload service advertised by server"
            return
        }
        $self SlotAt $serviceJid $MaxFileSize $name $size $mime $cmd $ecb
    }

    # A slot of $serviceJid (limit $max, 0 for none) for a caller that
    # PUTs itself: `slot`'s, and `message upload_slot`'s at a chat's
    # gateway (GatewayService), whose words say "gateway limit".
    method SlotAt {serviceJid max name size mime cmd ecb {what server}} {
        if {$size == 0} {
            $self SlotFailed $ecb "file is empty"
            return
        }
        # Refused here rather than on the PUT: the server would reject it, but
        # only after the caller had sent every byte.
        if {$max > 0 && $size > $max} {
            $self SlotFailed $ecb "file exceeds $what limit ($size > $max)"
            return
        }
        if {$mime eq ""} { set mime [attachment_mime $name] }
        $self RequestSlot $serviceJid $name $size $mime \
            [mymethod OnSlotForCaller $cmd $ecb $max [if {$what eq "gateway"} {string cat $serviceJid}] $mime]
    }

    # A gateway's slot for a host that PUTs itself ($gateway the service):
    # one on a host of neither the gateway's domain nor ours is refused
    # (GatewayPutHostOk), the host's own PUT being no public-only one.
    # `content_type` is the type the slot was asked for,
    # the Content-Type the host's PUT states: an encrypted file's slot
    # asks application/octet-stream (`message upload_slot`), not the
    # file's own type.
    method OnSlotForCaller {cmd ecb max gateway mime slot} {
        lassign $slot putUrl getUrl headers why
        if {$putUrl eq "" || $getUrl eq ""} {
            $self SlotFailed $ecb [if {$why ne ""} {string cat $why} else {string cat "server returned no slot"}]
            return
        }
        if {$gateway ne "" && ![$self GatewayPutHostOk $gateway $putUrl]} {
            $self SlotFailed $ecb "slot refused: a PUT host of neither the gateway nor the server"
            return
        }
        if {$cmd eq ""} return
        {*}$cmd [dict create put_url $putUrl get_url $getUrl \
            headers $headers max_file_size $max content_type $mime]
    }

    # A slot request has no transfer behind it, so there is no `file <Update>`
    # to carry a failure and the caller's own error leg is the only report.
    method SlotFailed {ecb why} {
        if {$ecb eq ""} {
            jlog warn "upload slot: $why"
            return
        }
        {*}$ecb $why
    }

    method RequestSlot {serviceJid filename size mime cmd} {
        $client iq request -type get -to $serviceJid \
            -payload [j request -ns $NS \
                -filename $filename -size $size -content-type $mime] \
            -command [mymethod OnSlotResult $cmd]
    }

    # The answer to a slot request, as {putUrl getUrl headers ""}, or
    # {"" "" {} WHY} when there is none. WHY is what the host's error
    # reads (the schema's notes on `file slot`): `slot refused: CONDITION`
    # with the stanza error's condition (`unknown` when it names none) and
    # the service's text after it (`: TEXT`) when it sent one, and
    # for XEP-0363 §5's <file-too-large/> the service's limit after it,
    # `slot refused: file-too-large max-file-size=N`, when it says one.
    method OnSlotResult {cmd stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set why "slot refused: [dict get [stanza_error $stanza] condition]"
            set tooLarge [xsearch $stanza error file-too-large -ns $NS -get node]
            if {$tooLarge ne ""} {
                set why "slot refused: file-too-large"
                set max [string trim [xsearch $tooLarge max-file-size -get body]]
                if {[::tacky::xmpp::isint $max] && $max >= 0} {
                    append why " max-file-size=$max"
                }
            } else {
                # The service's own words, on one line: what is full, and how
                # full (a quota's <resource-constraint/>).
                set text [string trim [regsub -all {\s+} [dict get [stanza_error $stanza] text] " "]]
                if {$text ne ""} { append why ": [string range $text 0 255]" }
            }
            {*}$cmd [list "" "" {} $why]
            return
        }
        set putUrl [xsearch $stanza slot put -get @url]
        set getUrl [xsearch $stanza slot get -get @url]
        # XEP-0363 §4.1: both URLs are HTTPS. A plain http slot would send the
        # file and its Authorization header in the clear, and an encrypted
        # share of it becomes an aesgcm:// link its recipients fetch as
        # https:// from a plain port.
        foreach u [list $putUrl $getUrl] {
            if {![string match -nocase https://* $u]} {
                # Scheme and host only: a slot's path and query are often
                # its capability (a signed token).
                jlog warn "upload slot: refused, not an https URL: [log_url $u]"
                {*}$cmd [list "" "" {} "slot refused: not an https URL"]
                return
            }
        }
        set headers {}
        # XEP-0363 §4.2 allows three header names; anything else a slot
        # names is dropped, so a service cannot make the client send
        # arbitrary headers to the upload URL. The values lose any newline,
        # as §4.2 requires of the client.
        xsearch $stanza slot put header -script h {
            set n [xsearch $h -get @name]
            set v [string map {\r "" \n ""} [xsearch $h -get body]]
            if {[string tolower $n] in {authorization cookie expires}} {
                lappend headers $n $v
            }
        }
        {*}$cmd [list $putUrl $getUrl $headers ""]
    }

    # --- Service discovery ----------------------------------------------

    # Uploads started before the probe finishes queue behind it instead of
    # each running their own disco#items plus a disco#info per component.
    method DiscoverService {cmd} {
        if {$Discovered} {
            {*}$cmd $ServiceJid
            return
        }
        lappend ServiceWaiters $cmd
        if {[llength $ServiceWaiters] > 1} return
        set Candidate ""
        set CandidateMax 0
        set domain [jid domain [$client cget -jid]]
        $client iq request -type get -to $domain \
            -payload [j query -ns $DISCO_ITEMS] \
            -command [mymethod IfProbe $ProbeGen OnDiscoItems]
    }

    # A probe answer, unless a drop has started a new probe since it was asked.
    method IfProbe {gen method args} {
        if {$gen != $ProbeGen} return
        $self $method {*}$args
    }

    method ServiceResolved {jid maxsize} {
        set ServiceJid $jid
        set MaxFileSize $maxsize
        set Deletes [expr {$jid ne "" && $CandidateDeletes}]
        set Discovered 1
        set ProbeError ""
        set waiters $ServiceWaiters
        set ServiceWaiters {}
        foreach cmd $waiters { {*}$cmd $ServiceJid }
    }

    method OnDiscoItems {stanza} {
        # No answer (the IQ's own deadline, a refusal): the domain itself
        # is still asked (an upload service on the VirtualHost needs no item),
        # but what is not found is not kept for the session: a timeout read as
        # "no items" would fail every upload "no upload service" until the
        # next reconnect. The waiters hear "" and
        # say why (OnDomainInfo).
        if {[xsearch $stanza -get @type] eq "error"} {
            set ProbeError [dict get [stanza_error $stanza] condition]
            set domain [jid norm [jid domain [$client cget -jid]]]
            $client iq request -type get -to $domain \
                -payload [j query -ns $DISCO_INFO] \
                -command [mymethod IfProbe $ProbeGen OnDomainInfo $domain]
            return
        }
        # The account's domain is probed first: Prosody's
        # mod_http_file_share (and other servers' upload modules) may sit on
        # the VirtualHost itself, which no disco#items lists (Conversations,
        # Gajim and Fluux read it too).
        set domain [jid domain [$client cget -jid]]
        set items [list [jid norm $domain]]
        xsearch $stanza query item -script it {
            set ij [xsearch $it -get @jid]
            if {$ij ne "" && [jid norm $ij] ni $items} { lappend items $ij }
        }
        $self ProbeNext $items
    }

    # The domain's disco#info after a disco#items that failed: its upload
    # service resolves the probe; none leaves nothing kept and the waiters
    # hearing "" (ProbeError says why).
    method OnDomainInfo {domain stanza} {
        $self Consider $domain $stanza
        if {$Candidate ne ""} {
            $self ServiceResolved $Candidate $CandidateMax
            return
        }
        set waiters $ServiceWaiters
        set ServiceWaiters {}
        foreach cmd $waiters { {*}$cmd "" }
    }

    # Probe the components one at a time until one advertises the upload
    # feature: the first is the upload service. Caches the result for the
    # rest of the session.
    method ProbeNext {items} {
        if {[llength $items] == 0 || $Candidate ne ""} {
            $self ServiceResolved $Candidate $CandidateMax
            return
        }
        set items [lassign $items first]
        $client iq request -type get -to $first \
            -payload [j query -ns $DISCO_INFO] \
            -command [mymethod IfProbe $ProbeGen OnDiscoInfo $first $items]
    }

    # A gateway (identity category gateway) is never the account's own
    # service, whatever it advertises: one that serves XEP-0363 takes
    # uploads for its own users' chats only, and the server lists it among
    # its items like any component (a gateway may advertise uploads on its
    # users' JIDs alone, not its domain, but another may not).
    method OnDiscoInfo {jidProbed rest stanza} {
        $self Consider $jidProbed $stanza
        $self ProbeNext $rest
    }

    # What $jidProbed's disco#info $stanza makes of it: the upload service
    # (Candidate) when it is the first to advertise XEP-0363, or nothing.
    method Consider {jidProbed stanza} {
        if {$Candidate eq "" && [llength [xsearch $stanza query feature @var $NS]] > 0
                && "gateway" ni [xsearch $stanza query identity -gather @category]} {
            set Candidate $jidProbed
            set CandidateMax [$self ReadMaxFileSize $stanza]
            set CandidateDeletes [expr {[llength [xsearch $stanza query feature @var $NS_DELETE]] > 0}]
        }
    }

    # XEP-0363 §3: the limit is the max-file-size of the XEP-0128 form
    # whose FORM_TYPE is urn:xmpp:http:upload:0, never of another form a
    # component's disco#info carries beside it. A FORM_TYPE field that is
    # not type='hidden' gives the form no type at all (XEP-0068 §4.3: it
    # MUST be ignored), so its max-file-size is no limit either.
    method ReadMaxFileSize {stanza} {
        set size 0
        foreach x [xsearch $stanza query x -ns jabber:x:data] {
            set formType ""
            set max ""
            foreach f [xsearch $x field] {
                switch -- [xsearch $f -get @var] {
                    FORM_TYPE {
                        if {[xsearch $f -get @type] eq "hidden"} {
                            set formType [string trim [xsearch $f value -get body]]
                        }
                    }
                    max-file-size { set max [string trim [xsearch $f value -get body]] }
                }
            }
            if {$formType eq $NS && [::tacky::xmpp::isint $max] && $max >= 0} {
                set size $max
            }
        }
        return $size
    }

    # --- XEP-0231 Bits of Binary --------------------------------------------
    #
    # The blobs are thumbnails (XEP-0264): published by the one sender that
    # cannot inline them (a Jingle offer, jinglefile.tcl; an IQ carries one
    # payload) through `$client bob put`, and served, kept and fetched by
    # modules/bob.tcl (`$client bob put|get|fetch`), loaded before this
    # module; a message inlines its <data/> and publishes nothing (message.tcl's
    # own BobData reads it straight off the stanza). This file keeps only
    # is_thumb_mime/thumb_max_bytes/thumb_data_uri/thumb_data_parts below:
    # what makes a blob a thumbnail at all, which the bob module's `keep`
    # still gates on since every caller of it is one.

    # Whether another account of the installation still holds the
    # downloaded file of $url: its key row for the file's hash, or (a
    # loaded account) a live row showing the url (backend urlShown).
    method HeldElsewhere {url} {
        set hash [$self UrlHash [$self SourceKey $url ""]]
        if {[llength [$self OtherAccountRows $hash]]} { return 1 }
        set backend [$client cget -owner]
        if {$backend ne "" && ![catch {$backend urlShown $url [$client AccountKey]} shown]
                && $shown} {
            return 1
        }
        return 0
    }

    # An anonymous account's removal (account.tcl remove, since
    # 1.3.0-rc1): the downloaded file of every attachment in its history
    # that no other account holds (HeldElsewhere) is deleted, with its
    # plaintext scratch copy and read cache entry, so a guest's room files
    # do not outlive it on disk (-data-dir/attachments, OPFS /store/data in
    # the browser). Answers how many were deleted.
    method ForgetDownloads {} {
        set n 0
        set seen {}
        foreach atts [$client message messagestore attachmentLists] {
            if {[catch {llength $atts}]} continue
            foreach att $atts {
                if {[catch {dict get $att url} url] || $url eq ""} continue
                set srcKey [$self SourceKey $url ""]
                set hash [$self UrlHash $srcKey]
                if {[dict exists $seen $hash]} continue
                dict set seen $hash 1
                set f [$self CachedFile $hash]
                if {$f eq "" || [$self HeldElsewhere $url]} continue
                $self ReadCacheDrop $hash
                catch {file delete -- [file join [$self ScratchRoot] [file tail $f]]}
                if {![catch {file delete -- $f}]} { incr n }
            }
        }
        return $n
    }

    # Drop the downloaded original, its key row, its read cache entry and
    # the hashes its shares advertised for a source. Only ever touches
    # hash-derived paths under our own roots, so the file behind a -path is
    # never at risk.
    method uncache {args} {
        array set opts {-url "" -path ""}
        array set opts $args
        set srcKey [$self SourceKey $opts(-url) $opts(-path)]
        set hash [$self UrlHash $srcKey]
        set full [$self AttachPath $srcKey $hash]
        $self ReadCacheDrop $hash
        catch {file delete -- [file join [$self ScratchRoot] [file tail $full]]}
        catch {file delete -- $full}
        $self DropAttachKey $hash
        $self RecordVerified $hash 0
        $self ThumbDrop $hash
        # The hashes its shares advertised go too, the old single record
        # with them: a stranger's bogus one would otherwise judge every
        # later download of the url.
        [$client store] commit [list \
            [::tacky::core::storage::op_module_delete [$client account_id] attachment_hashes $hash] \
            [::tacky::core::storage::op_module_delete [$client account_id] attachment_hash_failed $hash] \
            [::tacky::core::storage::op_module_delete [$client account_id] attachment_sha256 $hash] \
            [::tacky::core::storage::op_module_delete [$client account_id] attachment_hash $hash]]
    }

    # --- Thumbnails a host drew, kept -------------------------------------
    #
    # A host draws its own thumbnail from the plaintext (`read`, or a fetch
    # of its own) and hands it back with `set_thumbnail`, so that the next
    # time the chat is opened, this run or the next, the row draws from
    # `get_thumbnail` without decoding the original again, or fetching it
    # at all. They are kept as module state `thumbnail` under the source's
    # hash, in the account's store: a store encrypted at rest keeps them
    # encrypted, `storage lock` closes them with the rest, and nothing
    # derived from a picture is written beside the attachments (a scaled
    # private photograph is still the photograph). The value is one line,
    # "mime width height" (the original's size, so a row reserves its box
    # before paint), then the image's bytes; `thumbnail_meta` keeps "size
    # stamp" per hash, so the cap is enforced without reading the images.
    # Per account at most FILE_THUMB_CACHE_BYTES, the least recently used
    # dropped first (a get refreshes a stamp older than FILE_THUMB_REFRESH
    # seconds, so reading is not a write each time); one image over
    # FILE_THUMB_MAX_BYTES is refused. `uncache` drops it with the file.

    # The meta rows, read once per client into ThumbMeta.
    method ThumbIndex {} {
        if {$ThumbLoaded} return
        array unset ThumbMeta
        set ThumbBytes 0
        foreach {hash value} [[$client store] module_prefix [$client account_id] thumbnail_meta] {
            lassign [encoding convertfrom utf-8 $value] size stamp
            if {![string is wide -strict $size] || ![string is wide -strict $stamp]} continue
            set ThumbMeta($hash) [list $size $stamp]
            incr ThumbBytes $size
        }
        set ThumbLoaded 1
    }

    method ThumbKey {cmd opts} {
        set srcKey [$self SourceKey [dict get $opts -url] [dict get $opts -path]]
        if {$srcKey eq ""} { error "file $cmd: -url or -path is required" }
        return [$self UrlHash $srcKey]
    }

    # The ops that forget one thumbnail, the index updated to match.
    method ThumbForget {hash} {
        if {[info exists ThumbMeta($hash)]} {
            incr ThumbBytes -[lindex $ThumbMeta($hash) 0]
            unset ThumbMeta($hash)
        }
        set acc [$client account_id]
        return [list [::tacky::core::storage::op_module_delete $acc thumbnail $hash] \
                     [::tacky::core::storage::op_module_delete $acc thumbnail_meta $hash]]
    }

    method ThumbDrop {hash} {
        $self ThumbIndex
        [$client store] commit [$self ThumbForget $hash]
    }

    method set_thumbnail {args} {
        set opts [dict merge {-url "" -path "" -data "" -mime image/jpeg -width 0 -height 0} $args]
        set hash [$self ThumbKey set_thumbnail $opts]
        set data [dict get $opts -data]
        set mime [dict get $opts -mime]
        set n [string length $data]
        if {$n == 0} { error "file set_thumbnail: -data is empty" }
        if {$n > $FILE_THUMB_MAX_BYTES} {
            error "file set_thumbnail: $n bytes, at most $FILE_THUMB_MAX_BYTES"
        }
        if {![regexp {^image/[A-Za-z0-9.+-]+$} $mime]} {
            error "file set_thumbnail: -mime must be an image type, got \"$mime\""
        }
        foreach o {-width -height} {
            set v [dict get $opts $o]
            if {![string is integer -strict $v] || $v < 0} {
                error "file set_thumbnail: $o must be a non-negative integer"
            }
        }
        $self ThumbIndex
        set ops [$self ThumbForget $hash]
        # Oldest first, until the new one fits. Sorted only when something
        # must go: a sort of the whole index per thumbnail made filling a
        # cache of thousands quadratic.
        if {$ThumbBytes + $n > $FILE_THUMB_CACHE_BYTES} {
            set order [lsort -integer -index 1 [lmap h [array names ThumbMeta] {
                list $h [lindex $ThumbMeta($h) 1]
            }]]
            foreach entry $order {
                if {$ThumbBytes + $n <= $FILE_THUMB_CACHE_BYTES} break
                lappend ops {*}[$self ThumbForget [lindex $entry 0]]
            }
        }
        set stamp [tacky::clock seconds]
        set acc [$client account_id]
        set head [encoding convertto utf-8 "$mime [dict get $opts -width] [dict get $opts -height]"]
        lappend ops [::tacky::core::storage::op_module_put $acc thumbnail $hash $head\n$data] \
                    [::tacky::core::storage::op_module_put_text $acc thumbnail_meta $hash "$n $stamp"]
        [$client store] commit $ops
        set ThumbMeta($hash) [list $n $stamp]
        incr ThumbBytes $n
        return
    }

    # {data mime width height}: data '' (and mime '') when none is kept.
    tackymethod get_thumbnail {args} {
        set opts [dict merge {-url "" -path ""} $args]
        set hash [$self ThumbKey get_thumbnail $opts]
        set value [[$client store] module_get [$client account_id] thumbnail $hash]
        set nl [string first \n $value]
        if {$nl < 0} { return [dict create data "" mime "" width 0 height 0] }
        lassign [encoding convertfrom utf-8 [string range $value 0 $nl-1]] mime width height
        $self ThumbIndex
        if {[info exists ThumbMeta($hash)]} {
            lassign $ThumbMeta($hash) size stamp
            set now [tacky::clock seconds]
            if {$now - $stamp > $FILE_THUMB_REFRESH} {
                [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                    [$client account_id] thumbnail_meta $hash "$size $now"]]
                set ThumbMeta($hash) [list $size $now]
            }
        }
        return [dict create data [string range $value $nl+1 end] mime $mime \
            width $width height $height]
    }
}

proc read_file {path} {
    set fh [open $path rb]
    try { return [read $fh] } finally { close $fh }
}

# $len bytes of a file from byte $off ($len -1: to the end), the bytes
# `string range` would cut from read_file's: an offset past the end gives
# nothing, a length past it what there is.
proc read_file_range {path off len} {
    if {$off == 0 && $len < 0} { return [read_file $path] }
    if {$len == 0} {
        # Still errors as read_file does on a file that will not open.
        close [open $path rb]
        return ""
    }
    set fh [open $path rb]
    try {
        set size [file size $path]
        if {$off >= $size} { return "" }
        seek $fh $off
        if {$len < 0} { return [read $fh] }
        # Never more than $len bytes: a file still being written (a host's
        # path, a recording) may have grown since its size was read, so the
        # rest is cut to the length asked, which may be past any size.
        if {$len >= $size - $off} { return [string range [read $fh] 0 $len-1] }
        return [read $fh $len]
    } finally { close $fh }
}

# bytes_range: the same cut of bytes already in memory.
proc bytes_range {bytes off len} {
    if {$len < 0} { return [string range $bytes $off end] }
    return [string range $bytes $off [expr {$off + $len - 1}]]
}

# A file copied to a path through a sibling .part (::tacky::omemo::PartFor:
# a name of its own, 0600) and a rename, as
# write_file_atomic writes bytes: a piece at a time (`file copy`), never the
# file in memory.
proc copy_file_atomic {src path} {
    file mkdir [file dirname $path]
    set part [::tacky::omemo::PartFor $path]
    if {[catch {file copy -force -- $src $part} err opts]} {
        catch {file delete -force -- $part}
        return -options $opts $err
    }
    file rename -force -- $part $path
}

# A file the user saved (file export) given the mode a file newly made in
# its folder gets, the umask applied, not the scratch file's 0600: the user
# opens and shares it with other applications. Tcl cannot ask for the
# umask, so a probe beside it is made with plain defaults (0666 and the
# umask) and its mode read. Nothing on Windows, where there is no mode.
proc user_file_mode {path} {
    if {$::tcl_platform(platform) ne "unix"} return
    set dir [file dirname $path]
    for {set i 0} {$i < 100} {incr i} {
        set probe [file join $dir .[file tail $path].[pid]-[tacky::clock microseconds]-$i.mode]
        if {![catch {open $probe {WRONLY CREAT EXCL}} fh opts]} break
        if {[lindex [dict getdef $opts -errorcode {}] 1] ne "EEXIST"} { return -options $opts $fh }
    }
    close $fh
    try {
        set mode [file attributes $probe -permissions]
    } finally {
        catch {file delete -force -- $probe}
    }
    file attributes $path -permissions $mode
}

# Bytes to a path through a sibling .part (PartFor) and a rename, so a reader never
# sees a half-written file and a crash leaves the old one whole.
proc write_file_atomic {path bytes} {
    file mkdir [file dirname $path]
    set part [::tacky::omemo::PartFor $path]
    if {[catch {
        set out [open $part wb]
        try { puts -nonewline $out $bytes } finally { close $out }
    } err opts]} {
        catch {file delete -force -- $part}
        return -options $opts $err
    }
    file rename -force -- $part $path
}

# --- Shared attachment helpers (also used by message.tcl and storage.tcl) --

# Names the on-disk file for a download url (AttachPath), and the
# attachment_key row for an OMEMO one - both tacky_file and the storage
# migration engine need to land on the same hash for the same url.
proc attachment_url_hash {url} {
    return [::tacky::xmpp::sha1hex [encoding convertto utf-8 $url]]
}

# --- XEP-0264 thumbnails, carried in the stanza ----------------------------
#
# The only thumbnails Tacky handles. A host draws its own from a file already
# downloaded (the bytes `file read` hands it); one that arrives inside the
# message saves the download -- a picture draws before any
# HTTP request exists, so the autofetch policy does not mean a grey box for
# anyone outside the roster, and nothing tells the sender's chosen host our
# address just because a message was rendered.
#
# The bytes ride as XEP-0231 Bits of Binary (`<data xmlns='urn:xmpp:bob'/>`)
# in the same stanza, referenced by a `cid:` URI. We never issue the IQ that
# `cid:` may *also* be fetched with: a thumbnail not already in our hands is
# not worth a round trip, and asking for one tells the sender we read the
# message.

# The most we will take from a sender. A `<data/>` is inline in a stanza that
# is stored forever, so a generous cap is a way to be filled up.
proc thumb_max_bytes {} { return 65536 }

# The lower of two size caps, 0 meaning none.
proc download_cap {a b} {
    if {$a <= 0} { return $b }
    if {$b <= 0} { return $a }
    expr {min($a, $b)}
}

# What may be rendered from a `data:` URI. An allowlist, not a check for
# `image/*`: this string reaches an <img src> in a client, and the set of
# types that are pictures is small and known.
proc is_thumb_mime {mime} {
    return [expr {[string tolower $mime] in
        {image/png image/jpeg image/gif image/webp}}]
}


# The most a data form's XEP-0221 media may be (a CAPTCHA's picture or
# sound, inline as XEP-0231): more than a thumbnail, and still bounded.
proc form_media_max {} { return 1048576 }


# A `data:` URI for base64 that came off the wire, or "" if we will not have
# it: an unusable type, something that is not base64, or one too big. Built
# rather than passed through so a client can render the thumbnail with no
# decoding, no second request and nothing of ours to get wrong.
proc thumb_data_uri {mime b64 {max ""}} {
    if {![is_thumb_mime $mime]} { return "" }
    set clean [string map {" " "" "\n" "" "\r" "" "\t" ""} $b64]
    if {![regexp {^[A-Za-z0-9+/]+={0,2}$} $clean]} { return "" }
    # Four base64 characters are three bytes; checked before decoding so an
    # enormous one is refused rather than decoded to find out.
    if {$max eq ""} { set max [thumb_max_bytes] }
    if {[string length $clean] / 4 * 3 > $max} { return "" }
    return "data:[string tolower $mime];base64,$clean"
}

# The inverse: {mime base64} out of a `data:` URI, or {} if it is not one we
# made. What goes back on the wire as XEP-0231, so it is checked as strictly
# on the way out as on the way in: the size cap too (a host's 70 KB
# thumbnail would make a 95 KB stanza; XEP-0264 5). Never WebP on
# the way out ($outgoing 1): Dino refuses a WebP `data:`
# thumbnail and draws a bare download button, so a
# thumbnail sent to others is JPEG, PNG or GIF, and a WebP one (a host's,
# or one a forward carries on) goes as none; Tacky decodes no picture to
# convert it. $outgoing 0 is a received description's check (linkmeta),
# where WebP is still taken.
proc thumb_data_parts {uri {outgoing 1}} {
    if {![regexp {^data:([^;,]+);base64,([A-Za-z0-9+/]+={0,2})$} $uri -> mime b64]} {
        return {}
    }
    if {![is_thumb_mime $mime]} { return {} }
    if {$outgoing && [string tolower $mime] eq "image/webp"} { return {} }
    if {[string length $b64] / 4 * 3 > [thumb_max_bytes]} { return {} }
    return [list $mime $b64]
}

# The small PNG thumbnail a host may give beside its own (`send_file`'s
# `thumb-png`, since 1.3.0), as {base64 width height}, or {} when it is not
# one: a `data:image/png;base64` URI of at most 8 KiB whose bytes start
# with the PNG signature and an IHDR of at most 64 pixels on either side.
# Dino 0.5 draws only a `data:image/png` thumbnail, the first it can read
# (interop #66), so SfsNode names this one first; Tacky decodes no
# picture to make it from the host's JPEG.
proc thumb_png_parts {uri} {
    if {![regexp {^data:image/png;base64,([A-Za-z0-9+/]+={0,2})$} $uri -> b64]} {
        return {}
    }
    if {[string length $b64] > 10924} { return {} }
    if {[catch {binary decode base64 -strict $b64} bytes]} { return {} }
    if {[string length $bytes] < 24
            || [string range $bytes 0 7] ne "\x89PNG\r\n\x1a\n"
            || [string range $bytes 12 15] ne "IHDR"} {
        return {}
    }
    binary scan [string range $bytes 16 23] IuIu w h
    if {$w < 1 || $h < 1 || $w > 64 || $h > 64} { return {} }
    return [list $b64 $w $h]
}

# The host's PNG (`thumb-png`) as the tiny thumbnail an encrypted share in
# a chat without OMEMO carries (a host's aesgcm:// url; since 1.3.0), as
# thumb_png_parts gives it, or {}: a PNG thumb_png_parts takes, of at most
# 32 pixels a side and 2048 decoded bytes. Such a message carries the
# file's aesgcm:// key in the clear anyway, so a ~1 KB 32 px picture,
# drawn blurred until the file is fetched, tells whoever reads it nothing
# the key does not already give them; the JPEG thumbnail and the hash
# stay out.
proc thumb_tiny_parts {uri} {
    set parts [thumb_png_parts $uri]
    if {![llength $parts]} { return {} }
    lassign $parts b64 w h
    if {$w > 32 || $h > 32} { return {} }
    if {[string length [binary decode base64 $b64]] > 2048} { return {} }
    return $parts
}

# A URL as a log line may show it: its scheme and host (and port), with
# `/…` for whatever followed. An upload's GET URL, a gateway's media link
# (a signed token valid for a year), a storage URL: their path is the
# capability, and testers attach their logs to public issues. Anything
# that is no URL is `<url>`.
proc log_url {url} {
    if {![regexp {^([A-Za-z][A-Za-z0-9+.-]*)://([^/?#]*)(.*)$} $url -> scheme auth rest]} {
        return <url>
    }
    # user:password@ is no host
    set host [lindex [split $auth @] end]
    return "[string tolower $scheme]://$host[expr {$rest ne "" ? "/…" : ""}]"
}

# XEP-0454 aesgcm:// URL helpers. The fragment is hex(iv) || hex(key): the
# key is always the last 32 bytes (64 hex chars); the iv is whatever precedes
# it (12 bytes is what we and modern clients emit, but 16 is accepted on the
# way in).
proc is_aesgcm_url {url} {
    return [string match -nocase "aesgcm://*" $url]
}

# A XEP-0448 aes-256-cbc-pkcs7 source (Kaidan's, QXmpp's) as a url of our
# own: `aescbc://` and the https source's host and path, the
# fragment hex(iv) || hex(key), a 16-byte iv and a 32-byte key, 96 digits in
# all. It is fetched as https://, opened whole (CBC with PKCS #7 padding)
# and kept only when a hash its share advertised matches the plaintext, CBC
# having no integrity of its own; at rest it is kept as a Matrix or MTProto
# file is (KeepMtproto). The scheme is ours alone: no client sends it, and
# it goes on no wire but inside an OMEMO envelope, where it becomes the
# share's <encrypted/> source again (message.tcl EsfsSource).
proc is_aescbc_url {url} {
    return [string match -nocase "aescbc://*" $url]
}

proc aescbc_url {httpsUrl iv key} {
    regsub {^[a-zA-Z][a-zA-Z0-9+.-]*://} $httpsUrl {aescbc://} out
    return "$out#[binary encode hex $iv][binary encode hex $key]"
}

# {httpsUrl iv key} (raw bytes) of an aescbc:// url, "" for anything else
# or a fragment that is not 96 hex digits.
proc aescbc_parse {url} {
    if {![is_aescbc_url $url]} { return "" }
    set hash [string first "#" $url]
    if {$hash < 0} { return "" }
    set frag [string range $url [expr {$hash + 1}] end]
    if {[string length $frag] != 96 || ![regexp {^[0-9a-fA-F]+$} $frag]} { return "" }
    regsub -nocase {^aescbc://} [string range $url 0 [expr {$hash - 1}]] {https://} httpsUrl
    return [list $httpsUrl [binary decode hex [string range $frag 0 31]] \
        [binary decode hex [string range $frag 32 end]]]
}

# Whether a url's fragment is a file's key: an aesgcm:// (XEP-0454) or an
# aescbc:// one. Such a url never goes out where the wire is not encrypted.
proc is_media_key_url {url} {
    return [expr {[is_aesgcm_url $url] || [is_aescbc_url $url]}]
}

# Whether an attachment url off the wire is one we will fetch. A bare path, a
# UNC share, file:// and data: are not.
proc is_remote_attachment_url {url} {
    foreach scheme {http:// https:// aesgcm:// aescbc:// mxc:// megolm+https://} {
        if {[string match -nocase "$scheme*" $url]} { return 1 }
    }
    return 0
}

# A Matrix file's url (`mxc://server/id`, with the key, iv and hash of an
# encrypted one in its fragment: tacky::xmpp::matrix media_url), fetched
# through the Matrix module, which asks the gateway where its copy is.
proc is_mxc_url {url} {
    return [expr {[string match -nocase "mxc://*" $url] || [is_megolm_https_url $url]}]
}

# megolm/0's encrypted file with no gateway (megolm-0 §6): the ciphertext
# at an https url of the sender's upload service, its key, iv and hash in
# the fragment as an mxc's (tacky::xmpp::matrix media_url).
proc is_megolm_https_url {url} {
    return [string match -nocase "megolm+https://*" $url]
}

# An encrypted Matrix file's url: an mxc with the key, iv and hash in its
# fragment (160 hex digits). Such a file is kept at rest as the mode says,
# as an OMEMO or MTProto one is; a plain mxc as any plain share.
proc is_mxc_keyed_url {url} {
    return [regexp -nocase {^(mxc|megolm\+https)://[^#]+#[0-9a-f]{160}$} $url]
}

# Whether DATA is the plaintext of the encrypted Matrix file URL names:
# AES-256-CTR under the url's key and iv gives the ciphertext whose SHA-256
# the url carries (CTR is its own inverse, so this is the upload's own
# encryption done again).
proc mxc_plain {url data} {
    set b [binary decode hex [lindex [split $url #] end]]
    set iv [string range $b 0 15]
    set key [string range $b 16 47]
    set sha [string range $b 48 79]
    ::tacky::crypto::equal [::tacky::crypto::digest sha-256 \
        [::tacky::crypto::aes_ctr $key $iv $data]] $sha
}

# A url that names a cached copy by hash: a remote one, or a direct
# transfer's `p2p:` one (jinglefile.tcl), which is only ever on disk.
proc is_cached_attachment_url {url} {
    return [expr {[is_remote_attachment_url $url] || [is_p2p_url $url]
        || [string match -nocase mtproto:* $url]}]
}

# Build an aesgcm:// URL from the https:// GET URL plus raw iv/key bytes.
proc aesgcm_url {httpsUrl iv key} {
    regsub {^[a-zA-Z][a-zA-Z0-9+.-]*://} $httpsUrl {aesgcm://} out
    return "$out#[binary encode hex $iv][binary encode hex $key]"
}

# Parse an aesgcm:// URL into {httpsUrl iv key} (raw bytes), or "" if it isn't
# one or the fragment is malformed: the fragment is hex, the key its last 64
# digits (32 bytes), the iv the 24 (12 bytes, XEP-0454) or 32 (16 bytes,
# older senders) before them; or, 56 digits in all, a 12-byte iv and a
# 16-byte key, the form a XEP-0448 aes-128-gcm source takes here
# (esfs_url). Anything else -- another length, a digit that is not hex --
# is not an aesgcm url. The url is a peer's: the check is here so no caller
# decodes it first.
proc aesgcm_parse {url} {
    if {![is_aesgcm_url $url]} { return "" }
    set hash [string first "#" $url]
    if {$hash < 0} { return "" }
    set base [string range $url 0 [expr {$hash - 1}]]
    set frag [string range $url [expr {$hash + 1}] end]
    if {[string length $frag] ni {56 88 96} || ![regexp {^[0-9a-fA-F]+$} $frag]} {
        return ""
    }
    regsub -nocase {^aesgcm://} $base {https://} httpsUrl
    set split [expr {[string length $frag] == 56 ? 24 : [string length $frag] - 64}]
    set ivHex  [string range $frag 0 [expr {$split - 1}]]
    set keyHex [string range $frag $split end]
    return [list $httpsUrl [binary decode hex $ivHex] [binary decode hex $keyHex]]
}

# XEP-0448: the <encrypted xmlns='urn:xmpp:esfs:0'/> source of a XEP-0447
# share, as the aesgcm:// URL the rest of this module already fetches and
# decrypts. It is the same cipher -- AES-256-GCM, the tag after the
# ciphertext, a 12-byte iv (16 accepted) -- under a different envelope: the
# key and iv are base64 children here and a hex fragment there, so the one
# conversion is all that separates them. AES-128-GCM (a 16-byte key and a
# 12-byte iv) is the same with a shorter key, which the
# aesgcm:// form carries as its 56-digit fragment (aesgcm_parse).
# AES-256-CBC with PKCS #7 (aes-256-cbc-pkcs7) is the aescbc://
# url of ours (aescbc_parse): a 32-byte key and a 16-byte iv, or the 32-byte
# one Kaidan 0.16 (QXmpp 1.17) sends where XEP-0448 §4 says 128 bits, of
# which the first 16 bytes are the iv its files decrypt under. "" when the
# cipher is another, the key or iv has the wrong size, or no https source is
# named.
proc esfs_url {encNode} {
    set cipher [xsearch $encNode -get @cipher]
    set form aesgcm
    if {$cipher eq "urn:xmpp:ciphers:aes-256-gcm-nopadding:0"} {
        set keyLen 32
        set ivLens {12 16}
    } elseif {$cipher eq "urn:xmpp:ciphers:aes-128-gcm-nopadding:0"} {
        set keyLen 16
        set ivLens {12}
    } elseif {$cipher eq "urn:xmpp:ciphers:aes-256-cbc-pkcs7:0"} {
        set keyLen 32
        set ivLens {16 32}
        set form aescbc
    } else {
        return ""
    }
    if {[catch {
        set key [binary decode base64 -strict [string trim [xsearch $encNode key -get body]]]
        set iv  [binary decode base64 -strict [string trim [xsearch $encNode iv -get body]]]
    }]} {
        return ""
    }
    if {[string length $key] != $keyLen || [string length $iv] ni $ivLens} { return "" }
    if {$form eq "aescbc" && [string length $iv] == 32} {
        set iv [string range $iv 0 15]
    }
    # https only: the aesgcm:// form is fetched as https://, so an http
    # source would become a TLS fetch against a plain port that never works.
    foreach target [xsearch $encNode sources url-data -gather @target] {
        if {[string match -nocase "https://*" $target]} {
            return [${form}_url $target $iv $key]
        }
    }
    return ""
}

# Whether a XEP-0448 <encrypted/> source names a cipher esfs_url opens.
proc esfs_cipher_known {encNode} {
    return [expr {[xsearch $encNode -get @cipher] in {
        urn:xmpp:ciphers:aes-256-gcm-nopadding:0
        urn:xmpp:ciphers:aes-128-gcm-nopadding:0
        urn:xmpp:ciphers:aes-256-cbc-pkcs7:0}}]
}

# XEP-0300 sha-256 of a file, base64 as the <hash/> element carries it. The
# digest is ::tacky::omemo::sha256 (omemo.tcl, over tackycrypto); a build without the
# extension has none, and the caller treats that as "no hash", which
# XEP-0447 allows.
proc sha256_file_b64 {path} {
    return [binary encode base64 [hash_file_digest sha-256 $path]]
}

# The raw digest of the file at $path under $algo, read in pieces where the
# extension can (tacky::crypto::digest_file), so a large file is never held in
# memory whole; read whole otherwise.
proc hash_file_digest {algo path} {
    if {[llength [info commands ::tacky::crypto::digest_file]]} {
        if {$algo ni [hash_algos]} { error "unsupported hash function $algo" }
        return [::tacky::crypto::digest_file $algo $path]
    }
    return [hash_digest $algo [read_file $path]]
}

# --- XEP-0300 hashes -------------------------------------------------------
#
# The functions this build computes, by their text names: the MUST and
# SHOULD ones of XEP-0414 §5 (which XEP-0300 §4 defers to) that
# tacky::crypto::digest has, sha-256 first, the one every peer speaks and
# the one we send; BLAKE2b-256 and -512 too. A peer's hash in any other
# function is one we cannot check, never one we trust.
proc hash_algos {} {
    if {[llength [info commands ::tacky::crypto::digest]]} {
        return {sha-256 sha-512 sha3-256 sha3-512 blake2b-256 blake2b-512}
    }
    return {sha-256}
}

# The raw digest of $bytes under $algo; an error for a function not in
# hash_algos.
proc hash_digest {algo bytes} {
    if {$algo ni [hash_algos]} { error "unsupported hash function $algo" }
    if {[llength [info commands ::tacky::crypto::digest]]} {
        return [::tacky::crypto::digest $algo $bytes]
    }
    return [::tacky::omemo::sha256 $bytes]
}

# The {algo base64} pairs of the XEP-0300 <hash/> children of $node, as a
# peer wrote them (checked by hash_check, never trusted). Empty values and
# repeats of one function are dropped; the first of a function stands.
proc hash_nodes {node} {
    set out {}
    set seen {}
    # A share with no <file/> (a peer's, malformed) has no hashes.
    if {$node eq ""} { return $out }
    foreach h [xsearch $node hash -ns urn:xmpp:hashes:2] {
        set algo [string tolower [xsearch $h -get @algo]]
        set value [string trim [xsearch $h -get body]]
        if {$algo eq "" || $value eq "" || $algo in $seen} continue
        lappend seen $algo
        lappend out [list $algo $value]
    }
    return $out
}

# Check bytes against a peer's {algo base64} pairs: `ok` when every pair in
# a function we compute matches (at least one did), `mismatch` when one does
# not (a value that is not base64 is a mismatch), `unknown` when there was
# nothing we can compute.
proc hash_check {hashes bytes} {
    return [HashCheckWith $hashes [list hash_digest] $bytes]
}

# hash_check over the file at $path, hashed in pieces (hash_file_digest).
proc hash_file_check {hashes path} {
    return [HashCheckWith $hashes [list hash_file_digest] $path]
}

proc HashCheckWith {hashes digest subject} {
    set checked 0
    # Each function computed once: a share listing one twice (or a file
    # and its <checksum/> agreeing) is otherwise a second pass over it.
    set got [dict create]
    foreach pair $hashes {
        lassign $pair algo value
        if {$algo ni [hash_algos]} continue
        if {[catch {binary decode base64 -strict $value} want]} { return mismatch }
        if {![dict exists $got $algo]} {
            dict set got $algo [{*}$digest $algo $subject]
        }
        if {[dict get $got $algo] ne $want} { return mismatch }
        incr checked
    }
    return [expr {$checked ? "ok" : "unknown"}]
}

# The host of an http(s)/aesgcm URL, lower-cased, without userinfo or port;
# "" for anything else.
proc attachment_url_host {url} {
    if {![regexp -nocase {^(?:https?|aesgcm|aescbc)://([^/?#]*)} $url -> auth]} { return "" }
    set host [lindex [split $auth @] end]
    if {[string match {\[*} $host]} {
        # A bracketed IPv6 literal, its port after the bracket.
        set host [string range $host 0 [string first "\]" $host]]
    } else {
        set host [lindex [split $host :] 0]
    }
    return [string tolower $host]
}

# Whether $host is $domain or a subdomain of it, on a label boundary.
proc host_within {host domain} {
    set host [string tolower [string trimright $host .]]
    set domain [string tolower [string trimright $domain .]]
    if {$host eq "" || $domain eq ""} { return 0 }
    if {$host eq $domain} { return 1 }
    set suffix .$domain
    set n [string length $suffix]
    return [expr {[string length $host] > $n
        && [string range $host end-[expr {$n - 1}] end] eq $suffix}]
}

# Whether $host (attachment_url_host's form) is an IP literal: a bracketed
# IPv6 one, or digits and dots alone (an IPv4 one, or anything a resolver
# may take for one).
proc host_is_ip_literal {host} {
    set host [string trimright $host .]
    expr {[string match {\[*} $host] || [string first : $host] >= 0
        || [regexp {^[0-9.]+$} $host]}
}

# The registrable domain $domain is under, approximated without a public
# suffix list (the TG5B review of 1.2.14, L2): its last two labels, or its
# last three when those two are a common second-level suffix, a
# two-letter country's ac, co, com, edu, gov, net, org and their kin
# (co.uk, com.au, or.jp); "" when $domain has no label beyond that suffix.
# A private suffix of a hosting service (github.io, ...) is not known
# here: it reads as a registrable domain of its own.
proc registrable_domain {domain} {
    set labels [split [string tolower [string trimright $domain .]] .]
    set n [llength $labels]
    if {$n < 2 || "" in $labels} { return "" }
    set tld [lindex $labels end]
    set sld [lindex $labels end-1]
    set keep 2
    if {[string length $tld] == 2 && $sld in {ac co com edu gob gov go
            ltd me mil ne net nic or org plc sch}} {
        set keep 3
    }
    if {$n < $keep} { return "" }
    return [join [lrange $labels end-[expr {$keep - 1}] end] .]
}

# Filename component of a URL, with query/fragment stripped.
proc attachment_basename {url} {
    set bare [lindex [split $url "?#"] 0]
    return [file tail $bare]
}

# The sender's filename, safe to show: controls and bidi overrides are stripped,
# since in a label they hide the real extension. The url keeps the wire bytes.
proc attachment_display_name {url} {
    regsub -all {[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069]} \
        [attachment_basename $url] "" name
    return $name
}

# The filename at the end of a URL as its sender wrote it: an upload service
# percent-encodes a name that is not ASCII (Prosody and ejabberd both do), so
# a share with no <file><name/> of its own would show "%D0%A4%D0%BE.jpg".
# Decoded when the escapes are UTF-8, then made safe to show as any
# name is; left as it is otherwise.
proc attachment_url_name {url} {
    set raw [attachment_basename $url]
    if {[string first % $raw] >= 0 && [regexp {^[\x21-\x7e]*$} $raw]} {
        set bytes ""
        foreach piece [regexp -all -inline {%[0-9A-Fa-f]{2}|[^%]+|%} $raw] {
            if {[string length $piece] == 3 && [string index $piece 0] eq "%"} {
                append bytes [binary format H2 [string range $piece 1 2]]
            } else {
                append bytes $piece
            }
        }
        if {![catch {encoding convertfrom -profile strict utf-8 $bytes} dec]} {
            return [attachment_file_name $dec]
        }
    }
    return [attachment_display_name $raw]
}

# A filename a user chose, kept as it is -- letters of any script
# included -- with
# only what is unsafe in a name taken out: control and bidi characters
# (attachment_display_name's), anything up to a path separator, leading dots
# (no "..", no hidden file), and the bytes past $max of UTF-8, cut on a
# character boundary from the stem so the extension stays. "" when nothing
# is left.
proc attachment_file_name {name {max 240}} {
    regsub -all {[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069]} $name "" name
    set name [lindex [split $name "/\\"] end]
    set name [string trimleft [string trim $name] .]
    if {[string length [encoding convertto utf-8 $name]] <= $max} { return $name }
    set ext [file extension $name]
    if {[string length [encoding convertto utf-8 $ext]] > 16} { set ext "" }
    set stem [string range $name 0 end-[string length $ext]]
    set room [expr {$max - [string length [encoding convertto utf-8 $ext]]}]
    while {$stem ne "" && [string length [encoding convertto utf-8 $stem]] > $room} {
        set stem [string range $stem 0 end-1]
    }
    return [string trimright $stem .]$ext
}

# image (renderable inline) vs file (chip with open/save).
proc attachment_kind {nameOrUrl} {
    set ext [string tolower [file extension [attachment_basename $nameOrUrl]]]
    if {$ext in {.png .jpg .jpeg .gif .webp .bmp}} { return image }
    return file
}

# The {name type} an encrypted file's upload slot asks for (XEP-0363
# filename and content-type). $how 1: 16 random hex digits with no
# extension, and application/octet-stream -- for a message of OMEMO 2
# alone, whose envelope carries the real name, type and size (XEP-0446).
# $how `name`: the random digits with the extension of $name (lowercased,
# 1 to 10 letters or digits; none otherwise) and the type $mime (the name's
# when empty) -- for a message a device reads under OMEMO 0.3, which seals
# the body alone, so its readers have only the url: Conversations and Gajim
# tell a picture by the url's extension and the type served. The server
# then learns the file's kind, never its name.
proc upload_hidden_slot {{how 1} {name ""} {mime ""}} {
    set hex ""
    foreach rng {::tacky::crypto::random ::tacky::omemo::random} {
        if {![catch {binary encode hex [$rng 8]} hex]} break
        set hex ""
    }
    if {$hex eq ""} {
        set hex [format %08x%08x [expr {int(rand() * 0xffffffff)}] \
            [expr {int(rand() * 0xffffffff)}]]
    }
    if {$how ne "name"} { return [list $hex application/octet-stream] }
    set ext [string tolower [file extension [attachment_file_name $name]]]
    if {![regexp {^\.[a-z0-9]{1,10}$} $ext]} { set ext "" }
    if {$mime eq ""} { set mime [attachment_mime $name] }
    return [list $hex$ext $mime]
}

proc attachment_mime {name} {
    switch -- [string tolower [file extension $name]] {
        .png        { return image/png }
        .jpg - .jpeg { return image/jpeg }
        .gif        { return image/gif }
        .webp       { return image/webp }
        .bmp        { return image/bmp }
        .pdf        { return application/pdf }
        .txt        { return text/plain }
        .mp4        { return video/mp4 }
        .webm       { return video/webm }
        .mp3        { return audio/mpeg }
        .ogg - .oga { return audio/ogg }
        .opus       { return audio/ogg }
        .m4a        { return audio/mp4 }
        .aac        { return audio/aac }
        .wav        { return audio/wav }
        .xdc        { return application/webxdc+zip }

        default     { return application/octet-stream }
    }
}
