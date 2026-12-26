# The direct transfers under way: a record each (NewSession has its fields), its
# clocks, and its ends: failed, cancelled, the stream lost, the peer's
# terminate; and the row each was made for, remembered a while after.
#
# A clock bounds every phase: `keys` KEYS_WAIT_MS; `offering` the wait for a
# person's Accept, or the connect minute for a file asked again; `connecting`
# and `replacing` CONNECT_TIMEOUT_MS; `active` STALL_TIMEOUT_MS since the last
# byte, longer at the receiver; `flushing` DONE_GRACE_MS, then failed
# `unconfirmed`; `verifying` CHECKSUM_WAIT_MS; `done` TERMINATE_WAIT_MS for the
# peer's terminate.

tacky::type tacky_jinglefile_sessions {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes

    variable client
    variable facade

    variable Sessions {}   ;# sid -> dict (see NewSession)
    variable RowBySid {}   ;# sid -> {chat ts peer}: rows this device made for an offer,
    variable Swept 0    ;# attachments/p2p swept of what a crash left (SweepP2pCache)

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
    }

    destructor { cancel_instance_timers $selfns }

    # The direct transfers not over yet, an offer still unanswered among
    # them: what `storage close_main` waits for (tacky_type MainTierBusy).
    method live_count {} {
        # A sent file the receiver confirmed waits only for its terminate.
        set n 0
        dict for {sid s} $Sessions {
            if {[dict get $s state] ne "done"} { incr n }
        }
        return $n
    }

    # <checksum/> from the sender, <received/> from the receiver. A
    # checksum is only the receiving side's to hear; one that comes after
    # the last byte is what the file has been waiting for (Verify).
    # XEP-0166 §7.2.10: an empty session-info is a ping, acked; one whose
    # payload is not XEP-0234's <checksum/> or <received/> is refused
    # unsupported-info, as calls.tcl refuses one a call does not know.
    method HandleSessionInfo {stanza jingle sid from} {
        set kids [dict get $jingle children]
        if {[llength $kids] > 0} {
            set known 0
            foreach k $kids {
                if {[dict get $k ns] eq $::tacky_jinglefile::NS_FT && [dict get $k tag] in {checksum received}} {
                    set known 1
                }
            }
            if {!$known} {
                $self IqError $stanza unsupported-info
                return
            }
        }
        $self AckIq $stanza
        set s [dict get $Sessions $sid]
        set checksum [xsearch $jingle checksum -ns $::tacky_jinglefile::NS_FT -get node]
        if {$checksum ne ""} {
            if {[dict get $s direction] ne "recv"} return
            set hashes [hash_nodes [xsearch $checksum file -get node]]
            if {[llength $hashes] == 0} return
            dict set Sessions $sid remote_hashes $hashes
            if {[dict get $s state] eq "verifying"} { $facade Verify $sid }
            return
        }
        if {[llength [xsearch $jingle received -ns $::tacky_jinglefile::NS_FT]] > 0} {
            if {[dict get $s direction] eq "send" && [dict get $s state] in {active flushing}} {
                $facade Done $sid 0
            }
        }
    }

    method HandleSessionTerminate {stanza jingle sid from} {
        $self AckIq $stanza
        set s [dict get $Sessions $sid]
        set reason [lindex [xsearch $jingle reason * -get tag] 0]
        if {$reason eq ""} { set reason cancel }
        if {[dict get $s state] eq "complete" || [dict get $s state] eq "done"} {
            $self Teardown $sid
            return
        }
        # Every byte is here and the sender is done with the session: the
        # file is judged on the hashes in hand, with nothing more to wait for.
        if {[dict get $s state] eq "verifying"} {
            dict set Sessions $sid peer_ended 1
            $facade Verify $sid 1
            return
        }
        if {$reason eq "success" && [dict get $s direction] eq "send"
                && [dict get $s state] in {active flushing}} {
            $facade Done $sid 1
            return
        }
        # The peer ended it: no terminate of ours goes back. The reason
        # reaches the host in its own words: `declined`, `cancelled`, and
        # `expired` for an offer still waiting for the tap that its sender
        # gave up on (`timeout`, the offer timeout: the sender sends the
        # file through the server instead).
        dict set Sessions $sid peer_ended 1
        set fallback [expr {$reason ni {decline cancel}}]
        set why [reason_word $reason]
        if {[dict get $s state] eq "offered" && $reason in {timeout expired}} { set why expired }
        $self Fail $sid $why "" $fallback
    }

    # The session is over without the file. $jingleReason names what we
    # tell the peer ("" for nothing: the peer ended it); $fallback is what
    # the sender's caller is told about HTTP.
    method Fail {sid why {jingleReason ""} {fallback 0}} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        jlog inform "direct transfer $sid failed: $why"
        if {$jingleReason ne "" && ![dict get $s peer_ended]} {
            $self SendTerminate $sid [dict get $s peer] $jingleReason
        }
        if {[dict get $s direction] eq "recv"} {
            $self EndRow $sid [expr {$why in {cancelled declined expired} ? $why : "failed"}]
            $facade MaybeKeepPartial $sid $why
        }
        $client file p2pFail [dict get $s transfer_id] $why
        set cmd [dict get $s cmd]
        $self Teardown $sid
        if {$cmd ne ""} { {*}$cmd failed $why $fallback }
    }

    # cancel -sid SID: the user stopped it (the file module's `cancel`
    # reaches here through the transfer's cancel hook).
    method cancel {args} {
        array set opts {-sid ""}
        array set opts $args
        set sid $opts(-sid)
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        if {[dict get $s state] in {complete done}} return
        if {[dict get $s state] eq "offered"} {
            $facade decline -sid $sid
            return
        }
        jlog inform "direct transfer $sid cancelled"
        # One still waiting for keys was never offered.
        if {[dict get $s state] ne "keys"} { $self SendTerminate $sid [dict get $s peer] cancel }
        if {[dict get $s direction] eq "recv"} { $self EndRow $sid cancelled }
        set cmd [dict get $s cmd]
        $self Teardown $sid
        if {$cmd ne ""} { {*}$cmd cancelled }
    }

    # An incoming row that will never get its file says so.
    method EndRow {sid state} {
        set s [dict get $Sessions $sid]
        if {[dict get $s row_ts] eq ""} return
        catch {
            $client message mark_p2p_state -chat [dict get $s chat] \
                -id [$client message messagestore idAt [dict get $s chat] [dict get $s row_ts]] -state $state
        }
    }

    # A fresh stream invalidates every sid: nothing routes back to a
    # session that died with the old stream. The sender's rows fail (a
    # retry is an upload); the receiver's say so. A send still waiting for
    # keys was never offered, so its file goes by upload.
    method OnFreshStream {args} {
        foreach sid [dict keys $Sessions] {
            # A sent file the receiver confirmed is done; only its
            # terminate was still to come.
            if {[dict get $Sessions $sid state] eq "done"} {
                $self Teardown $sid
                continue
            }
            set waiting [expr {[dict get $Sessions $sid state] eq "keys"}]
            dict set Sessions $sid peer_ended 1
            $self Fail $sid "stream lost" "" $waiting
        }
        if {!$Swept} {
            set Swept 1
            $self SweepP2pCache
        }
    }

    # What a crash left under attachments/p2p: a receive's .part, a JET
    # send's staged .enc (and the .part of its atomic write). Teardown
    # deletes them, but a process that died mid-transfer never ran it.
    # Swept once, at the first <Ready>, sparing what a live session holds
    # and the starts kept for a resume (p2p_partial, MaybeKeepPartial): this
    # account's and every other's, which share the directory (backend
    # p2pHeld). With an account whose files cannot be told, none is deleted.
    method SweepP2pCache {} {
        if {[catch {file join [$client file Root -cache-dir] attachments p2p} dir]} return
        if {![file isdirectory $dir]} return
        set files [glob -nocomplain -directory $dir -types f -- *.part *.enc]
        if {![llength $files]} return
        set keep [$self HeldFiles]
        set backend [$client cget -owner]
        if {$backend ne "" && [catch {lappend keep {*}[$backend p2pHeld [$client AccountKey]]} err]} {
            jlog inform "direct transfers: what a crash left is not swept: $err"
            return
        }
        foreach f $files {
            if {[file normalize $f] in $keep} continue
            catch {file delete -- $f}
        }
    }

    # The files under attachments/p2p this account holds: its sessions' and
    # the starts it kept.
    method HeldFiles {} {
        set held {}
        dict for {sid s} $Sessions {
            foreach k {part wirepath} {
                if {[dict get $s $k] ne ""} { lappend held [file normalize [dict get $s $k]] }
            }
        }
        dict for {k p} [$facade StateList p2p_partial] { lappend held [file normalize $p] }
        return $held
    }

    method Teardown {sid} {
        if {![dict exists $Sessions $sid]} return
        set s [dict get $Sessions $sid]
        foreach t {timer offer_timer done_timer verify_timer term_timer} {
            catch {tacky::clock after cancel [dict get $s $t]}
        }
        $facade shut $sid
        foreach t {datachannel socks5 ibb} { [$facade way $t] drop $sid }
        # The ciphertext staged for a JET send, and a .part left behind.
        if {[dict get $s jet] && [dict get $s direction] eq "send"
                && [dict get $s wirepath] ne "" && [dict get $s wirepath] ne [dict get $s path]} {
            catch {file delete -- [dict get $s wirepath]}
        }
        # A .part kept for a resume (MaybeKeepPartial) stays.
        if {[dict get $s part] ne "" && [file exists [dict get $s part]] && ![dict get $s keep_part]} {
            catch {file delete -- [dict get $s part]}
        }
        dict unset Sessions $sid
        if {[dict exists $RowBySid $sid]} {
            tacky::clock after $::tacky_jinglefile::ROW_MEMORY_MS [mymethod ForgetRow $sid]
        }
    }

    method rowOf {sid chat ts peer} { dict set RowBySid $sid [list $chat $ts $peer] }

    method ForgetRow {sid} { dict unset RowBySid $sid }

    # {chat ts peer} of the row this device made for the offer $sid (peer:
    # the full JID that offered it), or "".
    method RowForSid {sid} {
        if {[dict exists $RowBySid $sid]} { return [dict get $RowBySid $sid] }
        return ""
    }

    # What the parts ask and write of a session. `get SID` is all of it.
    method holds {sid} { dict exists $Sessions $sid }

    method get {sid args} { dict get $Sessions $sid {*}$args }

    method getor {sid field default} { dict getdef $Sessions $sid $field $default }

    method set {sid args} {
        foreach {field value} $args { dict set Sessions $sid $field $value }
    }

    method put {sid s} { dict set Sessions $sid $s }

    method drop {sid field} { dict unset Sessions $sid $field }

    method forget {sid} { dict unset Sessions $sid }

    method ids {} { dict keys $Sessions }

    method all {} { return $Sessions }

    method NewSession {sid peer initiator direction} {
        return [dict create sid $sid peer $peer initiator $initiator direction $direction \
            transfer_id "" chat "" row_ts "" name "" size 0 mime "" \
            path "" wirepath "" wiresize 0 part "" transport "" transports {} \
            content_name "" pc "" channel_open 0 ibb_sid "" ibb_block $::tacky_jinglefile::IBB_BLOCK \
            jet 0 jet_profile "" cipher "" key "" iv "" security "" desc "" offer "" \
            seal 0 dtls_device "" dtls_trust "" omemo_fp "" thumb "" thumb_fetch "" \
            sent 0 received 0 window 0 state new offered_hashes {} remote_hashes {} \
            wire_hash "" verify_timer "" content_creator initiator \
            senders initiator range_offset 0 keep_part 0 resume_key "" \
            timer "" offer_timer "" done_timer "" term_timer "" peer_ended 0 cmd "" \
            replacing_dc 0 relay_only 0 \
            s5b_sid "" s5b_route "" s5b_local {} s5b_remote {} s5b_dst_ours "" \
            s5b_dst_theirs "" s5b_used "" s5b_peer_used "" s5b_dial "" s5b_queue {} \
            s5b_dialed "" s5b_inbound "" s5b_chan "" s5b_gen 0 s5b_gather "" \
            s5b_wait "" s5b_decided 0 s5b_loopback 0 s5b_relay 0]
    }

    method NewSid {} {
        binary scan [tacky::omemo::random 16] H* hex
        return "ft-$hex"
    }

    # The host-facing name of a transport: p2p for the data channel.
    method TransportName {transport} {
        return [expr {$transport eq "datachannel" ? "p2p" : $transport}]
    }

    method ArmConnectTimer {sid} {
        $self CancelConnectTimer $sid
        dict set Sessions $sid timer [tacky::clock after $::tacky_jinglefile::CONNECT_TIMEOUT_MS [mymethod OnConnectTimeout $sid]]
    }

    method CancelConnectTimer {sid} {
        if {![dict exists $Sessions $sid]} return
        catch {tacky::clock after cancel [dict get $Sessions $sid timer]}
        dict set Sessions $sid timer ""
    }

    # The connect timer's slot holds the stall watch once bytes may move;
    # every byte that moves (Progress) re-arms it.
    method ArmStallTimer {sid} {
        $self CancelConnectTimer $sid
        dict set Sessions $sid timer [tacky::clock after [$self StallMs $sid] [mymethod OnStall $sid]]
    }

    method StallMs {sid} {
        expr {$::tacky_jinglefile::STALL_TIMEOUT_MS + ([dict get $Sessions $sid direction] eq "recv" ? $::tacky_jinglefile::STALL_SLACK_MS : 0)}
    }

    method OnStall {sid} {
        if {![dict exists $Sessions $sid]} return
        dict set Sessions $sid timer ""
        if {[dict get $Sessions $sid state] ne "active"} return
        $facade OnTransportFailed $sid "no byte moved for [expr {[$self StallMs $sid] / 1000}] s"
    }

    method OnConnectTimeout {sid} {
        if {![dict exists $Sessions $sid]} return
        if {[dict get $Sessions $sid state] in {active flushing verifying complete done offered}} return
        $facade OnTransportFailed $sid "no transport within [expr {$::tacky_jinglefile::CONNECT_TIMEOUT_MS / 1000}] s"
    }

    method SendTerminate {sid peer reason {detail ""}} {
        set jingle [j jingle -ns $::tacky_jinglefile::NS_JINGLE -action session-terminate -sid $sid {
            j reason {
                j $reason
                if {$detail ne ""} { j #as-is $detail }
            }
        }]
        $client iq request -type set -to $peer -payload $jingle
    }

    # The full JID a session is latched to, exactly.
    method PeerMatches {sid from} {
        if {![dict exists $Sessions $sid] || ![jid valid $from]} { return 0 }
        return [expr {[jid norm [dict get $Sessions $sid peer]] eq [jid norm $from]}]
    }

    method AckIq {stanza} {
        lassign [xsearch $stanza -get {@from @id}] from id
        set ackArgs [list -type result -id $id]
        if {$from ne ""} { lappend ackArgs -to $from }
        $client write [j iq {*}$ackArgs]
    }

    # An IQ error (jinglenodes.tcl jingle_iq_error). RFC 6120 §8.3.3.18: a
    # resource-constraint is worth a retry later.
    method IqError {stanza condition} {
        jingle_iq_error $client $stanza $condition \
            [expr {$condition eq "resource-constraint" ? "wait" : "cancel"}]
    }

    # The live sessions, for the suites: sid -> dict.
    method sessions {} { return $Sessions }
}
namespace eval ::tacky_jinglefile_sessions { namespace path [list ::tacky_jinglefile {*}[namespace path]] }

# A Jingle reason as a host reads it: what the row's fail_reason and the
# transfer's -error say.
proc reason_word {reason} {
    switch -- $reason {
        decline { return declined }
        cancel  { return cancelled }
        default { return $reason }
    }
}
