# The registry of transfers: one record each, whoever moves the bytes (a
# download, an upload, a direct session), and what a host hears of it
# (`file <Update>`); its watch, for one that stops moving; its waiters; its one
# end (Terminal).
#
# A record's owner asks and writes it by `get`, `getor`, `has`, `set`, `drop`.

tacky::type tacky_file_transfers {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes

    variable client
    variable facade

    # id -> transfer
    variable Transfers -array {}
    # source -> the id of the download under way, which a second one joins
    variable DownloadByUrl -array {}
    variable Counter 0
    variable Serial 0         ;# every transfer's own number (Current)

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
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

    # The backend's transfer object, the one HTTP door (client/httptransfer.tcl).
    # A request names this account, for the certificates its user accepted
    # (CERTPIN, httptransfer.tcl's -acc).
    method Transfer {args} {
        if {[lindex $args 0] eq "request"} {
            lappend args -acc [$client AccountKey]
        }
        [$client cget -owner] transfer {*}$args
    }

    # The errorcode a transfer that failed with WHY has when its account is
    # disabled or gone, {} otherwise: what the transfer object refuses such
    # a request with (httptransfer.tcl Admit), also while `account disable`
    # is still at it.
    method OffCode {why} {
        if {$why eq "account disabled"} { return {TACKY ACCOUNT DISABLED} }
        if {[catch {$self Transfer Admit [$client AccountKey]} err opts]} {
            set code [dict getdef $opts -errorcode {}]
            if {[lrange $code 0 1] eq {TACKY ACCOUNT}} { return $code }
        }
        return {}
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

    # What a transfer's owner (downloads, uploads, a direct session) asks and
    # writes of it. `get ID` is all of it, "" when it is over.
    method holds {id} { info exists Transfers($id) }

    method get {id {field ""}} {
        if {$field ne ""} { return [dict get $Transfers($id) $field] }
        if {[info exists Transfers($id)]} { return $Transfers($id) }
    }

    method getor {id field default} { dict getdef $Transfers($id) $field $default }

    method has {id field} { dict exists $Transfers($id) $field }

    method set {id args} {
        foreach {field value} $args { dict set Transfers($id) $field $value }
    }

    method drop {id args} { set Transfers($id) [dict remove $Transfers($id) {*}$args] }

    # The download of $srcKey under way, or "", and its name as one.
    method underway {srcKey} {
        if {[info exists DownloadByUrl($srcKey)]} { return $DownloadByUrl($srcKey) }
    }

    method runs {srcKey id} { set DownloadByUrl($srcKey) $id }

    # The client is going: each ends failed, and is heard to.
    method abortAll {reason} {
        foreach id [array names Transfers] {
            if {[info exists Transfers($id)]} { $self Abort $id failed $reason }
        }
    }

    # The module is: nobody hears any more.
    method forgetAll {} {
        foreach id [array names Transfers] {
            catch {tacky::clock after cancel [dict get $Transfers($id) timer]}
            catch {$self Transfer forget [dict get $Transfers($id) httptoken]}
        }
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
            [tacky::clock after $::tacky_file::TIMEOUT_MS [mymethod Abort $id failed timeout]]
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
            if {[$facade GatewayPutFailed $id "PUT: stalled"]} return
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
                && !($state ne "done" && [$facade KeepPartial $t])} {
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
        set code [if {$state eq "failed"} { $self OffCode $reason }]
        foreach w [dict get $t cmds] {
            lassign $w command onerror
            if {$err ne "" && $onerror ne ""} {
                set c [list ::tacky::xmpp::refusal::coded $code {*}$onerror $err]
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

    method cancel {args} {
        array set opts {-id "" -url "" -path ""}
        array set opts $args
        set id $opts(-id)
        set srcKey [$facade SourceKey $opts(-url) $opts(-path)]
        if {$id eq "" && $srcKey ne "" \
                && [info exists DownloadByUrl($srcKey)]} {
            set id $DownloadByUrl($srcKey)
        }
        if {$id eq ""} return
        if {![info exists Transfers($id)]} {
            # An upload that waits for its room to say whether it is
            # encrypted is no transfer yet (message.tcl lobby defer).
            if {[$client has message]} { $client message LobbyCancel $id }
            return
        }
        $self Abort $id idle cancelled
    }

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
}
namespace eval ::tacky_file_transfers { namespace path [list ::tacky_file {*}[namespace path]] }
