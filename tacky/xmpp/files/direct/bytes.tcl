# The session's file: read out to a transport, written in from one; when it is
# all out (`flushing`), all in (`verifying`), judged by the hashes the sender
# gave, and put to rest.

tacky::type tacky_jinglefile_bytes {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes
    # Its sessions (sessions.tcl).
    option -sessions -readonly yes

    variable client
    variable facade
    variable sessions

    variable Fd -array {} ;# sid -> open channel (the file being sent or received)

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
        set sessions $options(-sessions)
    }

    destructor { cancel_instance_timers $selfns }

    # The next piece of the file for a transport, at most $most bytes, or ""
    # when none goes now: the session is not `active`, or all of it went.
    # Asked whether it is empty by its length: `eq ""` makes a text of the
    # bytes, which cost more than all the rest a piece goes through.
    method feed {sid most} {
        if {![info exists Fd($sid)] || ![$sessions holds $sid] || [$sessions get $sid state] ne "active"} return
        set piece [read $Fd($sid) $most]
        if {![string length $piece] && [eof $Fd($sid)]} { $self SentEverything $sid }
        return $piece
    }

    # $n bytes are with the transport; 1 when they were the last. Flushing
    # from this moment, not from the transport's next word: the receiver has
    # every byte as soon as they have drained, and may close its end right
    # after its receipt, which a sender still `active` took for a transport
    # that died, failing the transfer it had just finished.
    method gone {sid n} {
        set sent [expr {[$sessions get $sid sent] + $n}]
        $sessions set $sid sent $sent
        set last [expr {$sent >= [$sessions get $sid wiresize]}]
        $self Progress $sid
        if {!$last} { return 0 }
        if {[$sessions holds $sid]} { $self SentEverything $sid }
        return 1
    }

    method shut {sid} {
        catch {close $Fd($sid)}
        unset -nocomplain Fd($sid)
    }

    method OpenWire {sid} {
        set Fd($sid) [open [$sessions get $sid wirepath] rb]
        set off [$sessions get $sid range_offset]
        if {$off > 0} { seek $Fd($sid) $off }
        $sessions set $sid sent $off
    }

    # Whether the sender has handed over every byte: a channel or pc that
    # goes away then is the receiver done, not a failure.
    method AllSent {sid} {
        set s [$sessions get $sid]
        return [expr {[dict get $s direction] eq "send" && [dict get $s state] eq "active"
            && [dict get $s sent] >= [dict get $s wiresize] && [dict get $s wiresize] > 0}]
    }

    # The last byte went: the receiver's word (or a grace period) ends the
    # session. No <checksum/> follows (XEP-0234 §6.5 makes it optional):
    # the hash it would carry, of the wire bytes, is the one the offer
    # already named (DescriptionNode) or the request asked for
    # (HandleRequest), so the receiver has it in hand, verifies at its
    # last byte and may end the session before a checksum got there --
    # which would then draw an unknown-session error. A
    # file we could not hash has none to send either.
    method SentEverything {sid} {
        $self shut $sid
        $sessions set $sid state flushing
        $sessions set $sid done_timer [tacky::clock after $::tacky_jinglefile::DONE_GRACE_MS [mymethod OnDoneGrace $sid]]
        [$facade way [$sessions get $sid transport]] finish $sid
    }

    # No word from the receiver within the grace: the transfer fails
    # `unconfirmed`, with no fallback to HTTP. The receiver takes a file
    # only once it verifies and then says so (<received/>, a success
    # terminate), so silence is not a delivery. No upload follows, since
    # the peer may hold the file
    # after all; the user may send it again.
    method OnDoneGrace {sid} {
        if {![$sessions holds $sid]} return
        if {[$sessions get $sid state] ne "flushing"} return
        $sessions Fail $sid unconfirmed "" 0
    }

    # Bytes from the peer, over either transport.
    method OnBytes {sid bytes} {
        if {![$sessions holds $sid]} return
        # Its fields one by one, here and in `gone`: a session held in a
        # variable is copied whole by the next `set`, at every chunk.
        set state [$sessions get $sid state]
        # A byte past the last one announced, in the chunk that completes
        # the file or after it, is a sender that lied about the size.
        if {$state eq "verifying" && [string length $bytes]} {
            $sessions Fail $sid "more bytes than announced" failed-application 0
            return
        }
        if {![info exists Fd($sid)]} return
        if {$state ni {active connecting}} return
        set n [string length $bytes]
        set received [expr {[$sessions get $sid received] + $n}]
        set size [$sessions get $sid wiresize]
        if {$received > $size} {
            $sessions Fail $sid "more bytes than announced" failed-application 0
            return
        }
        if {[catch {puts -nonewline $Fd($sid) $bytes} err]} {
            $sessions Fail $sid "write: $err" failed-application 0
            return
        }
        $sessions set $sid received $received
        if {$state eq "connecting"} {
            $sessions set $sid state active
        }
        $self Progress $sid
        if {$received == $size} {
            $self Complete $sid
        }
    }

    method Progress {sid} {
        if {[$sessions get $sid state] eq "active"} { $sessions ArmStallTimer $sid }
        set loaded [$sessions get $sid [expr {[$sessions get $sid direction] eq "send" ? "sent" : "received"}]]
        $client file p2pProgress [$sessions get $sid transfer_id] [expr {min($loaded, [$sessions get $sid size])}]
    }

    # The receiver has every byte. The file is taken only once it verifies
    # (XEP-0234 §8): `verifying` until Verify says.
    method Complete {sid} {
        $self shut $sid
        $sessions set $sid state verifying
        $sessions CancelConnectTimer $sid
        $self Verify $sid
    }

    # Judge the bytes in the .part against every hash the sender gave, in
    # the offer or a <checksum/> (hash_check: all that we can compute must
    # match). A match is taken (Received); a mismatch ends the session
    # media-error and nothing is filed. With no hash we can compute yet the
    # checksum is waited for, CHECKSUM_WAIT_MS; $final (the sender has
    # ended the session, or the wait ran out) decides on what is here.
    # A JET file needs no hash: its GCM tag, under a key only the sender
    # and we hold, is checked when it lands (p2p_land), which is stronger.
    # A plain file with no hash we can compute -- none at all, or only in
    # functions we lack, which vouch for nothing more -- is kept, marked
    # unverified (some clients send none).
    method Verify {sid {final 0}} {
        set s [$sessions get $sid]
        set hashes [concat [dict get $s offered_hashes] [dict get $s remote_hashes]]
        if {[catch {hash_file_check $hashes [dict get $s part]} verdict]} {
            $sessions Fail $sid "cannot read the received bytes: $verdict" failed-application 0
            return
        }
        if {$verdict eq "unknown" && [dict get $s jet]} { set verdict ok }
        switch -- $verdict {
            ok {
                catch {tacky::clock after cancel [dict get $s verify_timer]}
                $self Received $sid
            }
            mismatch {
                $sessions Fail $sid "checksum mismatch" media-error 0
            }
            default {
                if {$final} {
                    $self Received $sid 0
                } elseif {[dict get $s verify_timer] eq ""} {
                    $sessions set $sid verify_timer \
                        [tacky::clock after $::tacky_jinglefile::CHECKSUM_WAIT_MS [mymethod OnChecksumWait $sid]]
                }
            }
        }
    }

    method OnChecksumWait {sid} {
        if {![$sessions holds $sid]} return
        $sessions set $sid verify_timer ""
        if {[$sessions get $sid state] ne "verifying"} return
        $self Verify $sid 1
    }

    # The file verified ($verified 0: it came with no hash at all and is
    # kept unverified): it goes to rest first (a JET file's tag is checked
    # there), then the receipt and the terminate. A file that will not land
    # ends the session media-error instead, so the sender never hears
    # success for a file we threw away.
    method Received {sid {verified 1}} {
        set s [$sessions get $sid]
        $sessions set $sid state complete
        set part [dict get $s part]
        if {[catch {
            set landed [$client file p2p_land -id [dict get $s transfer_id] -part $part \
                -name [dict get $s name] -key [dict get $s key] -iv [dict get $s iv] \
                -verified $verified]
        } err]} {
            jlog warn "direct transfer $sid: filing the received bytes failed: $err"
            if {![dict get $s peer_ended]} {
                $sessions SendTerminate $sid [dict get $s peer] media-error
            }
            $sessions EndRow $sid failed
            $client file p2pFail [dict get $s transfer_id] "at rest: $err"
            $sessions Teardown $sid
            return
        }
        if {![dict get $s peer_ended]} {
            set cname [dict get $s content_name]
            set creator [dict get $s content_creator]
            set jingle [j jingle -ns $::tacky_jinglefile::NS_JINGLE -action session-info -sid $sid {
                j received -ns $::tacky_jinglefile::NS_FT -creator $creator -name $cname
            }]
            $client iq request -type set -to [dict get $s peer] -payload $jingle
            $sessions SendTerminate $sid [dict get $s peer] success
        }
        # By the row's id (1.3.0 took -timestamp away); a row gone since
        # the offer has nothing to mark.
        set rowId [$client message messagestore idAt [dict get $s chat] [dict get $s row_ts]]
        if {$rowId ne ""} {
            $client message mark_p2p_received -chat [dict get $s chat] \
                -id $rowId -url [dict get $landed url] -verified $verified
        }
        $facade StateDrop p2p_offer "[dict get $s chat]|[dict get $s row_ts]"
        if {[dict get $s resume_key] ne ""} { $facade StateDrop p2p_partial [dict get $s resume_key] }
        $client file p2pDone [dict get $s transfer_id] [dict get $landed url]
        jlog inform "direct transfer $sid: received [dict get $s name] ([dict get $s size] bytes) from [dict get $s peer][expr {$verified ? "" : ", unverified: the sender gave no hash"}]"
        $sessions Teardown $sid
    }

    # The sender's end: the receiver said so, by its <received/> or its
    # success terminate ($peerEnded). The host hears `done` now either way;
    # after a <received/> the session waits in state `done` for the
    # receiver's terminate, which HandleSessionTerminate acks and tears
    # down (XEP-0166 §6.7: tearing it down here would have that terminate
    # refused unknown-session), and OnTerminateWait ends it with ours when
    # none comes.
    method Done {sid peerEnded} {
        set s [$sessions get $sid]
        $sessions set $sid state done
        foreach t {done_timer timer} {
            catch {tacky::clock after cancel [dict get $s $t]}
        }
        set hash [$facade WireHash $sid [dict get $s path]]
        set url [p2p_url $hash [dict get $s name]]
        $client file p2pDone [dict get $s transfer_id] $url
        jlog inform "direct transfer $sid: sent [dict get $s name] ([dict get $s size] bytes) to [dict get $s peer]"
        set cmd [dict get $s cmd]
        if {$peerEnded} {
            $sessions Teardown $sid
        } else {
            $sessions set $sid cmd ""
            $sessions set $sid term_timer [tacky::clock after $::tacky_jinglefile::TERMINATE_WAIT_MS [mymethod OnTerminateWait $sid]]
        }
        if {$cmd ne ""} { {*}$cmd ok $url $sid [dict get $s peer] }
    }

    # The receiver confirmed the file and never ended the session: we do.
    method OnTerminateWait {sid} {
        if {![$sessions holds $sid]} return
        $sessions set $sid term_timer ""
        if {[$sessions get $sid state] ne "done"} return
        $sessions SendTerminate $sid [$sessions get $sid peer] success
        $sessions Teardown $sid
    }

    # The receiver's .part under the cache dir. The sid is the peer's word
    # and could be `../x` or an absolute path, so the name is a random one
    # of ours, kept for the session (a replaced transport reopens it).
    method OpenPart {sid} {
        set dir [file join [$client file Root -cache-dir] attachments p2p]
        file mkdir $dir
        set part [$sessions get $sid part]
        if {$part eq ""} { set part [file join $dir [$sessions NewSid].part] }
        # A resumed file keeps its first `received` bytes, and nothing past
        # them: the sender goes on from there.
        set keep [$sessions get $sid received]
        if {$keep > 0 && [file isfile $part]} {
            set fd [open $part {WRONLY CREAT}]
            fconfigure $fd -translation binary
            chan truncate $fd $keep
            seek $fd $keep
            set Fd($sid) $fd
        } else {
            $sessions set $sid received 0
            set Fd($sid) [open $part wb]
        }
        $sessions set $sid part $part
        return $part
    }

    # A replaced transport starts the bytes over from where the session
    # started (the <range/> offset, 0 for a fresh one): the .part is
    # truncated there and the count reset.
    method RestartPart {sid} {
        $self shut $sid
        $sessions set $sid received [$sessions get $sid range_offset]
        return [$self OpenPart $sid]
    }
}
namespace eval ::tacky_jinglefile_bytes { namespace path [list ::tacky_jinglefile {*}[namespace path]] }
