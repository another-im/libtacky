if 0 {
    tacky_calls_clock - how old a propose is: the server's clock against
    ours, and, in the call tier, the windows in which a server's stamp is
    believed. The full tier has both from the message module.

    The call tier's stamp windows (the file header, "The call tier")
    What message/stamps.tcl keeps, kept here because the call tier
    has no message module to keep it, and read by the same rule
    (::tacky_message::trusted_stamp): our server's stamp is believed only
    in the offline window, the flush of XEP-0160 offline storage after a
    fresh session's initial presence, and our server's or our account's
    only in the resume window, the queue a resumed stream resends. Each
    ends OfflineWindowMs after the last stanza in (OfflineWindowCapMs at
    the latest), at a drop, or at the first live message from another
    party with no stamp the rule believes, as the message module's do.
    What it cannot have is the previous session's last activity, kept in
    the store (message/activity): its offline floor is the bound the
    message module takes on an account's first session, the session's
    start less OfflineFloorBoundUs. The floor keeps a row from sorting
    under the whole history; for a propose, older than a ring is missed
    however much older, and what bounds a caller writing our domain on
    its own is the window, in the full tier as here.
}

tacky::type tacky_calls_clock {
    option -client -readonly yes
    option -calls -readonly yes

    variable client
    variable calls

    variable StampWindow {}
    variable StampTimer ""
    variable StampOpenMs 0
    variable StampLastMs 0
    variable StampSessionUs ""
    variable StampDropUs ""

    # The call tier's copy of what message.tcl's ServerOffset keeps: our
    # server's clock less ours in microseconds (XEP-0202), "" until read or
    # learnt; whether accounts.db was read for it (once, at first need);
    # whether this session's own answer is in (OffsetFresh).
    variable ServerOffsetUs ""
    variable ServerOffsetRead 0
    variable ServerOffsetFresh 0

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set calls $options(-calls)
    }

    destructor { cancel_instance_timers $selfns }

    # How long a propose waited before it reached us, in microseconds on
    # our clock, read from the one <delay/> the message module trusts
    # (TrustedStamp: our server's stamp inside the offline or resume
    # window, or our own account's), so a caller cannot write our domain
    # on its own propose to log a missed call without ringing; "" when no
    # trusted stamp names an age, or the stamp is unreadable or in the
    # future. The stamp is written on the server's clock and the rule
    # hands it back on ours (trusted_stamp's server_offset_us, the offset
    # XEP-0202 measured): with the device's clock two minutes fast and no
    # offset, a propose the server held ten seconds would read as 130
    # seconds old here. In the call tier the rule
    # is the same proc's, over this module's own windows and offset
    # (StampWindow, CallTierOffset).
    method TrustedAge {stanza} {
        set from [xsearch $stanza -get @from]
        if {![jid valid $from]} { return "" }
        set chat [jid norm [jid bare $from]]
        set ts [$calls tier trustedStamp $chat $stanza]
        if {$ts eq ""} { return "" }
        return [expr {max(0, [tacky::clock microseconds] - $ts)}]
    }

    # The age past which a propose is missed without a ring: a ring, plus
    # StaleSkewAllowanceUs while no offset is known at all and this
    # session's answer is not in (the first session, a server without
    # urn:xmpp:time): that leaves the whole skew, and a propose within the
    # allowance rings as a live one. With an offset (this session's, or one
    # kept from an earlier session, the best guess for the stamp; one kept
    # that would age the propose is not believed before this session's
    # answer, HandleJmiPropose) the bound is the ring after the shift. The allowance is the skew
    # the message module forgives its windows (ResumeSkewUs). What a caller
    # writing our domain on its own propose can do is unchanged: outside
    # the windows the stamp is its claim and the propose rings; inside
    # them it could log a missed call only by backdating past this limit,
    # as it could past the ring before.
    method StaleLimitUs {} {
        set limit [expr {[$calls RingMs] * 1000}]
        # Once any offset is known the bound is the ring after the shift;
        # the allowance stands in for an offset never learnt.
        if {![$self OffsetFresh] && [$self KnownOffset] eq ""} { incr limit $::tacky_calls::StaleSkewAllowanceUs }
        return $limit
    }

    # Whether this session's own XEP-0202 answer is in: the message
    # module's in the full tier, this module's in the call tier.
    method OffsetFresh {} {
        $calls tier offsetFresh
    }

    # The offset as known in this tier: the message module's in the full
    # tier, CallTierOffset here; "" when none.
    method KnownOffset {} {
        $calls tier knownOffset
    }

    # $us, a stamp on the server's clock, on ours, by the offset as known
    # in this tier (message.tcl FromServerClock in the full tier,
    # CallTierOffset here); as written when none is known.
    method FromServerClock {us} {
        if {$us eq ""} { return "" }
        set off [$self KnownOffset]
        if {![string is wide -strict $off]} { return $us }
        return [expr {$us - $off}]
    }

    # The inverse: $us on our clock, on the server's (the call tier's
    # archive cursor read back as a `start` bound, client.tcl).
    method ToServerClock {us} {
        if {$us eq ""} { return "" }
        set off [$self KnownOffset]
        if {![string is wide -strict $off]} { return $us }
        return [expr {$us + $off}]
    }

    method CallTierFresh {} { return $ServerOffsetFresh }

    method CallTierStamp {chat stanza} {
        set myJid [$client cget -jid]
        if {$myJid eq ""} { return "" }
        ::tacky_message::trusted_stamp $stanza [jid bare $myJid] \
            [dict replace $StampWindow chat $chat server_offset_us [$self CallTierOffset]]
    }

    # The offset in the call tier: this session's answer when in, else the
    # copy the full tier (or an earlier call-tier session) kept in
    # accounts.db, which this client has open as its -call-store
    # (serverclock.tcl call_store_offset); "" when none is known. The
    # account's own store, where the message module keeps its own, is shut.
    method CallTierOffset {} {
        if {$ServerOffsetUs ne ""} { return $ServerOffsetUs }
        if {$ServerOffsetRead} { return "" }
        set ServerOffsetRead 1
        set cs ""
        catch {set cs [$client cget -call-store]}
        set ServerOffsetUs [::tacky_serverclock::call_store_offset $cs [$client AccountKey]]
        return $ServerOffsetUs
    }

    # A fresh stream in the call tier (OnFreshStream): ask the server its
    # time, as the message module does at its <Ready>. The answer comes
    # after the flush that follows our presence as likely as before it, so
    # the verdict on a propose in the flush is made under StaleLimitUs's
    # allowance; what is learnt is kept in accounts.db for the next wake.
    method LearnCallTierOffset {} {
        set ServerOffsetFresh 0
        catch {$client caps time -slack 1 -command [mymethod OnCallTierTime] \
            -onerror [list apply {{e} {}}]}
    }

    method OnCallTierTime {answer} {
        set off [::tacky_serverclock::settle_offset \
            [expr {[dict get $answer offset_ms] * 1000}] [$self CallTierOffset] \
            [expr {[dict getdef $answer slack_ms 0] * 1000}]]
        if {$off eq ""} return
        set ServerOffsetUs $off
        set ServerOffsetFresh 1
        set cs ""
        catch {set cs [$client cget -call-store]}
        ::tacky_serverclock::keep_call_store_offset $cs [$client AccountKey] $ServerOffsetUs
    }

    # <Ready> (offline) or <Resumed> (resume).
    method OpenStampWindow {kind args} {
        $self CloseStampWindow
        set now [tacky::clock microseconds]
        if {$kind eq "resume"} {
            set StampWindow [dict create resume 1 \
                session_start_us $StampSessionUs resume_floor_us $StampDropUs]
        } else {
            set StampSessionUs $now
            set StampWindow [dict create offline 1 offline_floor_us \
                [expr {$now - $::tacky_message::OfflineFloorBoundUs}]]
        }
        set StampDropUs ""
        set StampOpenMs [tacky::clock milliseconds]
        set StampLastMs $StampOpenMs
        set StampTimer [tacky::clock after $::tacky_message::OfflineWindowMs [mymethod StampWindowTick]]
    }

    method StampWindowTick {} {
        set StampTimer ""
        set now [tacky::clock milliseconds]
        set quiet [expr {$now - $StampLastMs}]
        set wait [expr {min($::tacky_message::OfflineWindowMs - $quiet,
            $StampOpenMs + $::tacky_message::OfflineWindowCapMs - $now)}]
        if {$wait <= 0} {
            $self CloseStampWindow
            return
        }
        set StampTimer [tacky::clock after $wait [mymethod StampWindowTick]]
    }

    method CloseStampWindow {} {
        set StampWindow {}
        if {$StampTimer ne ""} {
            tacky::clock after cancel $StampTimer
            set StampTimer ""
        }
    }

    method NoteStampInbound {args} {
        set StampLastMs [tacky::clock milliseconds]
    }

    # The first drop since the last <Ready> or <Resumed>: what a resume
    # resends was queued after it.
    method OnStampDrop {args} {
        if {$StampDropUs eq ""} { set StampDropUs [tacky::clock microseconds] }
        $self CloseStampWindow
    }

    # Every message as it came in (client.tcl's <Message>, a carbon
    # unwrapped): it keeps the window open, and one from another party
    # that is no JMI message and carries no stamp the rule believes is
    # live, so what was held for us has been handed over.
    method OnStampMessage {stanza} {
        $self NoteStampInbound
        if {$StampWindow eq {}} return
        set from [xsearch $stanza -get @from]
        if {![jid valid $from] || [jid matches-bare $from [$client cget -jid]]} return
        if {[xsearch $stanza -get @type] eq "groupchat"} return
        if {[llength [xsearch $stanza * -ns $::tacky_jingle::NS_JMI]]} return
        if {[$self CallTierStamp [jid norm [jid bare $from]] $stanza] ne ""} return
        $self CloseStampWindow
    }
}
# The facade's procs by their bare names.
namespace eval ::tacky_calls_clock { namespace path [list ::tacky_calls {*}[namespace path]] }
