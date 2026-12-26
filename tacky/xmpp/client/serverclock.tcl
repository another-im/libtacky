if 0 {
    tacky_serverclock - our server's clock against ours (XEP-0202), the
    message module's component `serverclock`.

    Every stamp our server or the account's archive wrote is on the
    server's clock; a row's time is on ours. The offset between the two,
    the server's clock less ours in microseconds, moves one onto the other
    (fromServer, toServer: message/stamps.tcl, "One clock"). It is
    asked once a fresh stream (learn, from message.tcl OnReady and from a
    walk that must bound by a stamp), measured by caps time at the round
    trip's midpoint, and kept in the account's store (module_state
    message/server_offset) and in accounts.db for the call tier (whose
    client has no message module: calls.tcl CallTierOffset), so the next
    session files by it before its own answer is in.

    A measurement moves the offset only past a deadband (settle_offset):
    the noise of the round trip must not reorder the rows of one archive
    run. And one run files every page by one offset: an answer that moves
    it while a run is out waits for the run's end (applyPending, which the
    message module calls when the last run settles).

    The message module keeps its old method names for the other modules
    (ServerOffset, FromServerClock, ToServerClock, ServerOffsetFresh,
    VerdictOffset, ServerOffsetAnswered), delegated here.
}

tacky::type tacky_serverclock {
    option -client -readonly yes
    option -message -readonly yes

    variable client
    variable message

    # Our server's clock less ours (XEP-0202), "" until learnt or read from
    # the store; whether this stream asked, and whether this stream's
    # answer is in (fresh: calls.tcl's stale verdict is exact only then).
    variable OffsetUs ""
    variable Asked 0
    variable Fresh 0
    # 1 once offset looked in both stores and found none: every row and
    # every live stanza asks it (fromServer, message/stamps.tcl window), and
    # a server that never answers urn:xmpp:time must not cost each of them
    # the stores' queries. An answer sets OffsetUs.
    variable Looked 0
    # A measured offset that differs from the one rows are being filed by
    # while an archive run is out (OnAnswer): applied when no run is
    # (applyPending), so one run files every page by one offset.
    variable PendingUs ""

    # How far a measured offset may be from 0, or from the one in hand,
    # and count as the same (settle_offset).
    typevariable OffsetDeadbandUs [expr {5 * 1000000}]
    # The largest offset believed, measured or kept (plausible_offset).
    typevariable OffsetMaxUs [expr {12 * 3600 * 1000000}]

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
    }

    # Our server's clock less ours in microseconds, as last learnt (this
    # session, or kept from an earlier one in module_state
    # message/server_offset of the account's store, or the copy both tiers
    # keep in accounts.db, call_store_offset); "" when never.
    method offset {} {
        if {$OffsetUs ne ""} { return $OffsetUs }
        if {$Looked} { return "" }
        if {![catch {[$client store] module_get_text [$client account_id] message server_offset} v]
                && [plausible_offset $v]} {
            set OffsetUs $v
            return $v
        }
        set cs ""
        catch {set cs [$client cget -call-store]}
        set v [call_store_offset $cs [$client AccountKey]]
        if {$v ne ""} { set OffsetUs $v } else { set Looked 1 }
        return $v
    }

    # How far the offset in hand may be off (settle_offset), kept beside it;
    # 0 for one kept without.
    method heldSlack {} {
        if {[catch {[$client store] module_get_text [$client account_id] message server_offset_slack} v]
                || ![string is wide -strict $v]} { return 0 }
        return $v
    }

    # Whether this session's own answer is in: the offset in hand is then
    # this stream's measurement and not an earlier session's, which a
    # clock set since would have outdated (calls.tcl's stale verdict
    # forgives the skew until then).
    method fresh {} {
        return $Fresh
    }

    # $us, a stamp on our server's clock, on ours: less the offset as last
    # learnt, or as it is when none was ever learnt. What every row time
    # read off a trusted <delay/> or the archive goes through (the
    # message module's message/stamps.tcl, "One clock").
    method fromServer {us} {
        if {$us eq ""} { return "" }
        set off [$self offset]
        if {$off eq ""} { return $us }
        return [expr {$us - $off}]
    }

    # The inverse: $us, a moment on our clock, on the server's. What a
    # stamp written to be read back by fromServer takes (the call tier's
    # kept rows, client.tcl CallInboxReplay).
    method toServer {us} {
        if {$us eq ""} { return "" }
        set off [$self offset]
        if {$off eq ""} { return $us }
        return [expr {$us + $off}]
    }

    # A fresh stream (message.tcl OnReady): asked again at once. Every
    # stamp the server wrote is moved onto our clock by the offset, and
    # the call module's stale verdict is exact once this session's answer
    # is in. Asked before the archive is, so what the walk files is placed
    # by the freshest answer the round trip allows. One measured while
    # the last stream's run was out goes in first, before this stream's
    # run files anything.
    method ready {} {
        set Asked 0
        set Fresh 0
        set Looked 0
        $self applyPending
        $self learn
    }

    # Ask our server its time once a session (caps time): at every fresh
    # <Ready> (ready), and from the walks that must bound by a stamp
    # (walkstarts.tcl serverBound, reorderSettled) on a stream that has not.
    method learn {} {
        if {$Asked || ![$message IsLive]} return
        set Asked 1
        if {[catch {$client caps time -slack 1 -command [mymethod OnAnswer] \
                -onerror [list apply {{e} {}}]}]} return
    }

    method OnAnswer {answer} {
        set held [$self offset]
        set slack [expr {[dict getdef $answer slack_ms 0] * 1000}]
        set off [settle_offset [expr {[dict get $answer offset_ms] * 1000}] $held $slack [$self heldSlack]]
        if {$off eq ""} {
            jlog warn "XEP-0202: the server's time is [dict get $answer offset_ms] ms from ours; not believed"
            return
        }
        if {$off eq $held} { set slack [expr {min($slack, [$self heldSlack])}] }
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] message server_offset $off] [::tacky::core::storage::op_module_put_text \
            [$client account_id] message server_offset_slack $slack]]}
        set cs ""
        catch {set cs [$client cget -call-store]}
        keep_call_store_offset $cs [$client AccountKey] $off
        # One run files every page by one offset: an answer that moves it
        # while a run is out (the answer and the run's pages race at a
        # fresh stream) waits for the run's end, and until then this
        # session's answer counts as not in (fresh: the call module's
        # stale verdict keeps forgiving the skew).
        if {[$message CatchupBusy] && $off != ($held eq "" ? 0 : $held)} {
            set PendingUs $off
            return
        }
        set PendingUs ""
        set OffsetUs $off
        set Fresh 1
    }

    # The offset a verdict on a moment (calls.tcl: a propose's age) is to
    # use: this session's answer even while it waits for a run's end to
    # move the rows (PendingUs), else the one in force; "" none.
    method verdictOffset {} {
        if {$PendingUs ne ""} { return $PendingUs }
        return [$self offset]
    }

    # Whether this session's answer is in, applied to the rows or not.
    method answered {} {
        expr {$Fresh || $PendingUs ne ""}
    }

    # The offset OnAnswer held for a run's end, in force now that no run
    # is out.
    method applyPending {} {
        if {$PendingUs eq "" || [$message CatchupBusy]} return
        set OffsetUs $PendingUs
        set PendingUs ""
        set Fresh 1
    }

    # The offset a measurement of $us makes, the one in hand being $old
    # ("" none): 0 within OffsetDeadbandUs of agreement, and $old kept while
    # the measurement is within it of $old. A row's time is the server's
    # stamp less the offset, so the offset must not move by the noise of
    # its measurement (the round trip's asymmetry, a server writing whole
    # seconds): else an archive run whose first pages were filed before
    # this session's answer and the rest after it stores a burst of one
    # chat's messages out of order by the few milliseconds the answer moved
    # it. Agreement to the deadband is no skew to correct, and so is an
    # $old within it of none: this rule never makes one, so it was kept
    # from an earlier build or measurement (180 ms held while the session
    # measured -74 ms filed our own delayed messages 180 ms early,
    # interop#88 bug 5), and held against a measurement now settled to 0
    # it was never let go. It counts as 0, and a measurement within the
    # deadband of none replaces it.
    #
    # $slack is how far the measurement may be off: half its round trip, for
    # the server wrote the answer anywhere in it. One that waited behind a
    # flood (Openfire's offline store at the sign-in: asked and written at
    # once, read 13.7 s later) measured 6.4 s of skew between two clocks that
    # agreed, and 330 rows were filed that much late (2026-12-25). So the
    # answer is a range, $us give or take $slack: an offset in hand, else
    # none, that lies within it stays, and one outside moves to its nearest
    # edge, which is all the answer proves. $oldSlack is the one in hand's:
    # one learnt from a slow answer is no agreement to keep within the
    # deadband, and a closer answer replaces it.
    proc settle_offset {us old {slack 0} {oldSlack 0}} {
        # Past OffsetMaxUs it is no clock skew a device that can still
        # check our server's certificate has, but a server's broken
        # answer (a local time written as UTC): none.
        if {![plausible_offset $us]} { return "" }
        # Our own clock was set back between the question and the answer:
        # the answer proves nothing.
        if {$slack < 0} { return "" }
        set band $::tacky_serverclock::OffsetDeadbandUs
        set from 0
        if {[string is wide -strict $old]} { set from $old }
        if {abs($us - $from) <= $slack} {
            set us $from
        } else {
            set us [expr {$us > $from ? $us - $slack : $us + $slack}]
        }
        if {abs($us) < $band} { set us 0 }
        if {[string is wide -strict $old] && abs($old) < $band} { set old 0 }
        if {[string is wide -strict $old] && abs($us - $old) < $band
                && !($oldSlack >= $band && $slack < $oldSlack)} { return $old }
        return $us
    }

    # Whether $us is an offset to believe at all (OffsetMaxUs).
    proc plausible_offset {us} {
        expr {[string is wide -strict $us] && abs($us) <= $::tacky_serverclock::OffsetMaxUs}
    }

    # The copy of the offset both tiers keep in accounts.db (module_state
    # message/server_offset of the account's row there), for the call tier,
    # whose client has no message module and no store of the account's
    # (calls.tcl CallTierOffset): the offset in microseconds, or "" when
    # there is no accounts.db, no row, or none kept.
    proc call_store_offset {callStore jid} {
        if {$callStore eq "" || $jid eq ""} { return "" }
        if {[catch {::tacky::callinbox::call_account $callStore $jid} acc] || $acc eq ""} { return "" }
        if {[catch {$callStore module_get_text $acc message server_offset} v]
                || ![plausible_offset $v]} { return "" }
        return $v
    }

    # Write $us there; nothing where there is nowhere to write it.
    proc keep_call_store_offset {callStore jid us} {
        if {$callStore eq "" || $jid eq ""} return
        if {[catch {::tacky::callinbox::call_account $callStore $jid} acc] || $acc eq ""} return
        catch {$callStore commit [list [::tacky::core::storage::op_module_put_text \
            $acc message server_offset $us]]}
    }
}
