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
# A direct transfer (jinglefile.tcl drives it through the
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
# Thumbnails are the host's: it decodes the plaintext bytes `read` hands it, a
# ciphertext-at-rest file's included, at whatever size its display needs.
#
# Downloaded originals live under the data dir; upload staging under the
# cache dir, since a purge can regenerate it.
#
# The bytes are moved outside Tacky: the GET and the PUT go
# through the backend's transfer object (client/httptransfer.tcl), which hands them
# through Tacky's own client, to the host program, or refuses,
# as the backend's -transfer says. Everything else -- which URL, when, the gates,
# the XEP-0454 key, decryption, the rows, progress -- stays here.
#
# An MTProto secret chat's file (mtproto.tcl) is `mtproto:<id>/<chat tag>/<name>`: the
# ciphertext stays on the gateway's network until the user opens it (never fetched
# automatically: -auto ends it idle, mtproto-lazy), then the gateway is asked
# for an https url of it on the account's own upload service, the bytes
# are fetched as any download's and AES-256-IGE opened in memory as they
# land, and the file is kept at rest as an OMEMO one is (KeepOpened): on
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
# with Range and If-Range (httptransfer.tcl -offset): the bytes, a ciphertext's
# as any, are resumed as bytes, and judged, decrypted and checked only once
# whole, exactly as a download in one go (OnDownloaded). A failure of that
# check, the size cap or a refused redirect leaves nothing, as before.
#
# XEP-0454 (OMEMO media): `upload -encrypt 1` AES-256-GCMs the file, PUTs the
# ciphertext, and returns an aesgcm:// URL carrying the key/iv in its fragment;
# `download` recognises that scheme and fetches the https:// form.
#
# At rest, two modes, chosen by the installation setting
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
# of its own (message sealing uploadPeer).

foreach part {io.tcl names.tcl urls.tcl datauris.tcl} {
    source [file join [file dirname [info script]] $part]
}
unset part

# The read cache's byte bound (tacky_file ReadCachePut): 256 MiB, but 32 MiB
# in the wasm build, whose heap is capped (the browser client's 1 GiB) and
# whose tab an iPhone kills as a whole when page and worker together run past
# its budget.
proc read_cache_bytes {os} {
    expr {$os eq "Emscripten" ? 33554432 : 268435456}
}

tacky::type tacky_file {
    option -client -readonly yes

    # An HTTP transfer fails when nothing moves for TIMEOUT_MS: the watch
    # (Watch) is re-armed by every progress report, so a large file on a
    # slow link runs as long as it keeps moving. The transfer object's own
    # deadline, the whole exchange on every backend, is only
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
    typevariable SENDERS_MAX 500

    variable client
    # Smaller in a browser (read_cache_bytes): there the cache is wasm heap,
    # which on an iPhone shares one tab's memory budget with the page.
    # (Set by the typeconstructor: a typevariable's value is read in snit's
    # compiler, which has none of this file's procs.)
    typevariable FILE_READ_CACHE_BYTES 268435456
    typeconstructor {
        set FILE_READ_CACHE_BYTES [read_cache_bytes $::tcl_platform(os)]
    }
    typevariable FILE_READ_CACHE_COUNT 32
    typevariable FILE_THUMB_CACHE_BYTES 67108864
    typevariable FILE_THUMB_REFRESH 86400
    # The first wait after a 429 or 503 (downloads.tcl).
    typevariable RETRY_BASE_MS 3000
    # Where opened copies go when it is there (reading.tcl).
    typevariable SHM /dev/shm
    # GatewayHostsForTest: hosts taken as a gateway's in the integration
    # rig, whose stand-in gateway hands out the server's own slots on
    # 127.0.0.1 (never set outside a suite).
    typevariable GatewayHostsForTest {}

    # The parts. What a host calls has a line of its own (tools/api reads it).
    component trustedsenders
    delegate method trusted_senders to trustedsenders
    delegate method trust_sender to trustedsenders
    delegate method untrust_sender to trustedsenders
    delegate method sender_admitted to trustedsenders
    foreach name {
        TrustedSenders sendersTs SenderTrusted SenderEntry SendersView SendersChangedHere
        SetSenders SendersMoved SendersStore SendersLegacy SendersOnReady SendersMirror
        SendersFromStore SendersTake SendersSettled SendersMove ApplySendersItem
    } { delegate method $name to trustedsenders }
    component autofetch
    foreach name {
        AutofetchMax AutofetchPolicy AutofetchAllowed AdmitsSender SenderIsContact IsRoom
        RoomSenderJid OwnService AutofetchRefusal AutofetchHostAllowed AutofetchHop OwnHost
    } { delegate method $name to autofetch }
    component uploadservice
    delegate method services to uploadservice
    delegate method slot to uploadservice
    delegate method delete_upload to uploadservice
    foreach name {
        GatewayPutPublic GatewayPutHostOk GatewayTooLarge AtGateway GatewayService
        OnGatewayDomainInfo OnGatewayInfo serviceLost serviceClosing probeError
        OnServiceForDelete OnUploadDeleted DeleteFailed OnServiceForSlot SlotAt
        OnSlotForCaller SlotFailed RequestSlot OnSlotResult DiscoverService IfProbe
        ServiceResolved OnDiscoItems OnDomainInfo ProbeNext OnDiscoInfo Consider
        ReadMaxFileSize
    } { delegate method $name to uploadservice }
    component drawnthumbs
    delegate method set_thumbnail to drawnthumbs
    delegate method get_thumbnail to drawnthumbs
    foreach name {
        ThumbIndex ThumbKey ThumbForget ThumbDrop
    } { delegate method $name to drawnthumbs }
    component hashes
    foreach name {
        HashesToCheck ExpectHashes HashRecords HashSender ExpectedHashes NoteHashVerdict
        FailedHashes ForwardHashes Sha256Of RecordSha256 PlainSha256 JudgingHashes
        HashVerdictFile AnyHashVerdict
    } { delegate method $name to hashes }
    component atrest
    delegate method uncache to atrest
    foreach name {
        OnTheFly Settle Seal KeepOpened FinishSeal SealedByAnother OtherAccountRows Unseal
        AttachListing CachedFile AttachKeyRow StoreAttachKey DropAttachKey Verified
        VerifiedRecord RecordUnchecked RecordVerified Root UrlHash AttachPath HeldElsewhere
        ForgetDownloads
    } { delegate method $name to atrest }
    component sweep
    foreach name {
        OnSetting Sweep SealOnce SweepStart EmitSweep SweepCancel Sweeping SweepStep
        OmemoUrls SweepFile
    } { delegate method $name to sweep }
    component reading
    delegate method describe to reading
    delegate method read to reading
    delegate method export to reading
    delegate method plain_copy to reading
    foreach name {
        PlainSize ReadPlain ReadCachePut ReadCacheDrop ReadOrderList ReadCacheClear
        scratchGone ScratchRoot PlainPath
    } { delegate method $name to reading }
    component transfers
    delegate method cancel to transfers
    delegate method p2p_open to transfers
    foreach name {
        OnInterrupted OnStreamBack StreamLive Transfer NewTransfer holds get getor has set
        drop underway runs abortAll forgetAll Current live_count SetTransfer EmitUpdate
        ProgressCb Watch OverMaxBytes Abort AddWaiter Terminal p2pProgress p2pState
        p2pTransport p2pDone p2pFail
    } { delegate method $name to transfers }
    component downloads
    delegate method download to downloads
    foreach name {
        partialsGone KeepPartial ServeLocal ServeCached Finish DownloadCapped Download
        StartFetch RetryLater Refetch MarkPartial OnMtprotoSource OnMatrixSource
        LiftAutofetch
    } { delegate method $name to downloads }
    component landing
    delegate method p2p_land to landing
    delegate method OnDownloaded to landing
    component staging
    delegate method StageData to staging
    delegate method SweepStaged to staging
    delegate method EncryptToTemp to staging
    component uploads
    delegate method upload to uploads
    foreach name {
        UploadSealed Upload UploadOwn OnGatewayForUpload OnGatewaySlot OnServiceForUpload
        PlainNamePut DropPersonal OnSlotForUpload GatewayPutFailed Restage PutProgress
        OnPutDone
    } { delegate method $name to uploads }

    constructor args {
        $self configurelist $args
        set client $options(-client)
        install trustedsenders using tacky_file_trustedsenders $self.trustedsenders -client $client -facade $self
        install autofetch using tacky_file_autofetch $self.autofetch -client $client -facade $self
        install uploadservice using tacky_file_uploadservice $self.uploadservice -client $client -facade $self
        install drawnthumbs using tacky_file_drawnthumbs $self.drawnthumbs -client $client -facade $self
        install hashes using tacky_file_hashes $self.hashes -client $client -facade $self
        install atrest using tacky_file_atrest $self.atrest -client $client -facade $self
        install sweep using tacky_file_sweep $self.sweep -client $client -facade $self
        install reading using tacky_file_reading $self.reading -client $client -facade $self
        install transfers using tacky_file_transfers $self.transfers -client $client -facade $self
        install downloads using tacky_file_downloads $self.downloads -client $client -facade $self -transfers $transfers
        install landing using tacky_file_landing $self.landing -client $client -facade $self -transfers $transfers
        install staging using tacky_file_staging $self.staging -client $client -facade $self
        install uploads using tacky_file_uploads $self.uploads -client $client -facade $self -transfers $transfers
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
        # XEP-0264 thumbnails: the bytes ride as XEP-0231 (base/bob.tcl,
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
        $self forgetAll
        $self scratchGone
        $self partialsGone
        # The decrypted buffers go with the module: a `storage lock` destroys
        # the clients, so nothing decrypted outlives the key that opened it.
        $self ReadCacheClear
        catch {$trustedsenders destroy}
        catch {$autofetch destroy}
        catch {$uploadservice destroy}
        catch {$drawnthumbs destroy}
        catch {$hashes destroy}
        catch {$atrest destroy}
        catch {$sweep destroy}
        catch {$reading destroy}
        catch {$transfers destroy}
        catch {$downloads destroy}
        catch {$landing destroy}
        catch {$staging destroy}
        catch {$uploads destroy}
    }

    method OnDisconnect {args} {
        $self OnInterrupted
        $self serviceLost
    }

    # The client is going (tacky_client shutdown): every transfer ends
    # failed with the reason, its request cancelled, its timer and temp
    # file gone, while the modules waiting on it (message, for an upload's
    # row) are still there to hear it; a probe's waiters go the same way.
    method OnClosing {args} {
        set reason [dict get $args -reason]
        $self serviceClosing
        $self abortAll $reason
    }

    # accept -id ID | decline -id ID: an offer's answer.
    tackymethod accept {args} {
        array set opts {-id ""}
        array set opts $args
        set id $opts(-id)
        if {$id eq "" || ![$transfers holds $id]} { error "no such transfer" }
        $client jinglefile accept -sid [$transfers get $id sid]
        return
    }

    tackymethod decline {args} {
        array set opts {-id ""}
        array set opts $args
        set id $opts(-id)
        if {$id eq "" || ![$transfers holds $id]} { error "no such transfer" }
        $client jinglefile decline -sid [$transfers get $id sid]
        return
    }

    # request_direct -chat CHAT -id ID: ask the device that offered a
    # row's file directly for it again (XEP-0234 §5), once its transfer
    # ended without the file; resumed from the bytes kept, when any
    # (direct/resume.tcl, Request). Answers the transfer's id: its progress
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

    # What a transfer is keyed by, and the url its <Update> echoes: the wire
    # url, or the local file when there is no url yet. Fixed by the pair, so a
    # caller can match an update without knowing which one we served.
    method SourceKey {url path} {
        return [if {$url ne ""} {string cat $url} else {string cat $path}]
    }

}

# The lower of two size caps, 0 meaning none.
proc download_cap {a b} {
    if {$a <= 0} { return $b }
    if {$b <= 0} { return $a }
    expr {min($a, $b)}
}

# Its parts (README.md). The type's namespace is there by now.
foreach part {
    trustedsenders.tcl autofetch.tcl uploadservice.tcl drawnthumbs.tcl hashes.tcl
    atrest.tcl sweep.tcl reading.tcl transfers.tcl downloads.tcl landing.tcl staging.tcl
    uploads.tcl
} {
    source [file join [file dirname [info script]] $part]
}
unset part
