if 0 {
    When a stanza that came was sent: the message module's part `stamps`.

    A row's time is the XEP-0203 <delay/> only when the party that can vouch
    for it wrote the stamp and the stanza came the way that party's stamps
    come; never later than now, and else the arrival. A <delay from=.../> is
    the sender's to write and nothing authenticates it, so the name alone
    vouches for nothing: a peer writing our server's domain would otherwise
    backdate its message to 1970 and bury it, or pin it as the chat's last
    with 2099 and, once read, move the read point past every later message.
    So (trusted_stamp, below) a stamp is believed of
      our server's domain, in the offline window: the flush of XEP-0160
          storage right after a fresh session's initial presence; and not
          from before our previous session's last activity (OfflineFloorUs),
          as nothing older was stored for us
      our server's domain or our own account, in the resume window: the
          XEP-0198 queue a resumed stream resends, which Prosody stamps with
          our bare JID and ejabberd with our domain; and not from before the
          resumed session began, nor the drop the resume ends (ResumeFloorUs)
      either, in both windows, not from before the previous stream was last
          heard alive less a minute (HeardFloorUs): what the server held for
          us came after it
      the room, for its own groupchat during its join history, between our
          self-presence and the subject that ends it (XEP-0045 7.2.15);
          never for a private message
      our own account, on a stanza from our own account
    The first two floors are each less ResumeSkewUs, the clocks' disagreement.
    The archive's stamp is the other trusted one; it is read off the
    <forwarded/> the archive wrote, not here.

    A 1:1 message that carries no trusted stamp, whoever's it has, is live and
    ends the offline and resume windows; a stamp the server did write keeps
    them open, as the flush is made of those. They end on quiet too (Tick),
    and at a drop.

    One clock. A row's time is on this device's clock, whichever way the row
    came: a live message is stamped as it arrives, our own as it is sent (the
    stamp doubles as the row's id), and a stamp our server or the archive
    wrote is moved onto ours by the offset XEP-0202 measured (serverclock)
    where it becomes a row time or an age. Taken as written, a stamp from a
    server two minutes off would file what came while we were away under what
    came live before it, and a call held for ten seconds would read as 130
    old and be missed without ringing. Ours, not the server's: our own sends
    could not be moved, and it is the clock the person reads the times
    against. With no offset ever learnt a stamp is taken as written. Rows
    already stored are not moved.

    The face:
      live CHAT STANZA           a live stanza's row time; may end a window
      trusted CHAT STANZA        the believed stamp alone, or ""; changes
                                 nothing
      withinSecond CHAT STANZA TS   a stamp written to the second, after
                                 what the chat holds of that second
      copyIsLive STANZA TS       a MUX service's copy that is no history
      heldAt STANZA, held STANZA    our server's own <delay/>: when, whether
      window CHAT                what is open, as trusted_stamp takes it
      up HEARDFLOOR, resumed HEARDFLOOR, inbound, active
      down                       {heard slept}: when the link was last
                                 alive, and whether the process slept since
      joining ROOM, joins ROOM, joined -jid ROOM   a room's join history:
                                 begins, is arriving, is over

    Kept in the account's store: message/activity, when this device was last
    active on the account.

    The proc trusted_stamp is the rule with no object: the call tier asks it
    over windows of its own (calls/clock.tcl). The knobs (OfflineWindowMs,
    ResumeSkewUs ..) are the message module's.
}

tacky::type tacky_message_stamps {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    # Whether our server's stamps are the offline flush's, with the timer
    # that ends either window.
    variable OfflineWindow 0
    variable OfflineTimer ""
    # When the open window (offline or resume) began, and when the last
    # message or presence came in, in milliseconds (Tick).
    variable WindowOpenMs 0
    variable LastInboundMs 0
    # The resume window: whether what the server resends on a
    # resumed stream is arriving, and when the session it resumes began
    # (microseconds, "" before the first fresh <Ready>).
    variable ResumeWindow 0
    variable SessionStartUs ""
    # When the link last dropped (the first <Interrupted>/<Disconnect> since
    # the last <Ready> or <Resumed>), and, for the stream a resume brought
    # back, that drop: the server resends what it queued after it and what
    # we had not acked just before it, so a resent stamp much older than
    # the drop is no queued stanza's, however long ago the session began
    # (SessionStartUs alone, after days of resumes, covered days).
    variable DropUs ""
    variable ResumeFloorUs ""
    # The rooms whose join history is still arriving: room bare JID -> 1.
    variable JoinHistory {}
    # The offline window's floor: when this device was last
    # active on the account before this session, in microseconds. Nothing
    # the server stored offline predates our previous session's last
    # activity, so a server-looking stamp from before it (less the skew)
    # is a peer's and not the row time. Read from the store at <Ready>
    # (module_state message/activity, which `active` writes at every
    # <Ready>, <Resumed> and drop and, at most once a minute, on live
    # traffic, so a run that dies without a drop still leaves a floor
    # close to its end); on the first session, with none stored, it is
    # the session's start less OfflineFloorBoundUs, as far back as the
    # first walk reads the archive anyway. The moment written is the
    # last the link was known alive (LinkHeard): a phone that slept
    # notices the drop at its wake, hours after the link died, and a
    # floor written then refused every stamp of the flush that followed.
    variable OfflineFloorUs ""
    # The backdating bound of both windows:
    # when the previous stream was last heard alive (StoredLinkHeard, what
    # the drop stored), moved onto the server's clock by its offset and less
    # BackdateMarginUs, or less ResumeSkewUs with no offset learnt; "" with
    # no stored moment. What the server stored offline or queued for a
    # resume came after the link last spoke, so a stamp naming our server
    # or account from before it is a peer's (the module gives it, heardFloor).
    variable HeardFloorUs ""
    # When `active` last wrote.
    variable StoredUs 0
    # A copy given within this is no history, and a call it invites to rings.
    typevariable CopyLiveUs 10000000

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    destructor {
        if {$OfflineTimer ne ""} { tacky::clock after cancel $OfflineTimer }
    }

    # ---- the stream ----------------------------------------------------

    # A fresh session: what the server stored while we were away comes now,
    # none of it from before the previous session's last activity.
    method up {heardFloor} {
        set SessionStartUs [tacky::clock microseconds]
        set DropUs ""
        set ResumeFloorUs ""
        set floor [$self Stored]
        set OfflineFloorUs [expr {$floor eq "" ? $SessionStartUs - $::tacky_message::OfflineFloorBoundUs : $floor}]
        set HeardFloorUs $heardFloor
        $self active 1
        $self Open
    }

    # The stream resumed: what the server queued while the link was down
    # comes now, under its own <delay/>.
    method resumed {heardFloor} {
        $self active 1
        set ResumeFloorUs $DropUs
        set HeardFloorUs $heardFloor
        set DropUs ""
        $self Open resume
    }

    # A drop. One noticed at a wake ends a link that died hours before: the
    # moment is the link's last (LinkHeard).
    method down {} {
        set link [$self LinkHeard]
        if {$DropUs eq ""} { set DropUs [lindex $link 0] }
        $self active 1
        $self Close
        set JoinHistory {}
        return $link
    }

    # {heard slept}: when the link was last known alive, in microseconds,
    # and whether the process has slept since (the session's word, conn
    # status: last_heard_ms, slept). While it has, what is read is the
    # kernel's buffer from before the sleep as likely as the server's word
    # now, so the moment stands where the link last proved itself; else it
    # is now. Now too for a connection that says nothing of it.
    method LinkHeard {} {
        set now [tacky::clock microseconds]
        set st {}
        catch {set st [$client conn status]}
        if {![dict exists $st slept] || ![dict get $st slept]} { return [list $now 0] }
        set heard [dict getdef $st last_heard_ms 0]
        if {![string is wide -strict $heard] || $heard <= 0} { return [list $now 1] }
        return [list [expr {min($heard * 1000, $now)}] 1]
    }

    # The store's record of when this device was last active on the
    # account (active), in microseconds, or "" when none was ever
    # written: the first session of this device, or an install from before
    # the record was kept.
    method Stored {} {
        if {[catch {[$client store] module_get_text [$client account_id] message activity} at]
                || ![string is wide -strict $at] || $at <= 0} {
            return ""
        }
        return $at
    }

    # Record that the session is alive now, for the next fresh session's
    # offline floor (OfflineFloorUs). Forced at the session's own events;
    # live traffic refreshes it at most once an ActivityNoteUs, so a long
    # run costs one write a minute and not one a stanza.
    method active {{force 0}} {
        set now [tacky::clock microseconds]
        if {!$force && $now - $StoredUs < $::tacky_message::ActivityNoteUs} return
        set StoredUs $now
        set at [lindex [$self LinkHeard] 0]
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] message activity $at]]}
    }

    # ---- the windows ---------------------------------------------------

    # The offline window (live): opened by a fresh session's <Ready>,
    # closed by the first live 1:1 message that carries no server stamp, by
    # OfflineWindowMs with nothing coming in (or OfflineWindowCapMs in
    # all), or by a drop. A resumed stream has none (the server kept the
    # session, and nothing was stored offline for it) but opens the resume
    # window instead (kind resume), which ends the same ways.
    method Open {{kind offline}} {
        $self Close
        if {$kind eq "resume"} {
            set ResumeWindow 1
        } else {
            set OfflineWindow 1
        }
        set WindowOpenMs [tacky::clock milliseconds]
        set LastInboundMs $WindowOpenMs
        set OfflineTimer [tacky::clock after $::tacky_message::OfflineWindowMs [mymethod Tick]]
    }

    # A message or a presence came in.
    method inbound {args} {
        set LastInboundMs [tacky::clock milliseconds]
    }

    # The window's timer: it ends the window once the stream has been quiet
    # for OfflineWindowMs, or once it has lasted OfflineWindowCapMs, and
    # otherwise looks again when the quiet would be long enough. A timer
    # event is served between the deliverer's batches (client.tcl), so a
    # replay still being worked through has just moved LastInboundMs.
    method Tick {} {
        if {$OfflineTimer ne ""} { tacky::clock after cancel $OfflineTimer }
        set OfflineTimer ""
        set now [tacky::clock milliseconds]
        set quiet [expr {$now - $LastInboundMs}]
        if {$quiet >= $::tacky_message::OfflineWindowMs || $now - $WindowOpenMs >= $::tacky_message::OfflineWindowCapMs} {
            $self Close
            return
        }
        set wait [expr {min($::tacky_message::OfflineWindowMs - $quiet, $WindowOpenMs + $::tacky_message::OfflineWindowCapMs - $now)}]
        set OfflineTimer [tacky::clock after $wait [mymethod Tick]]
    }

    method Close {} {
        set OfflineWindow 0
        set ResumeWindow 0
        if {$OfflineTimer ne ""} {
            tacky::clock after cancel $OfflineTimer
            set OfflineTimer ""
        }
    }

    # A room's history follows our self-presence there, to its subject.
    method joining {roomJid} { dict set JoinHistory [jid norm [jid bare $roomJid]] 1 }
    method joins {room} { dict exists $JoinHistory $room }
    method joined {args} {
        if {[catch {jid norm [jid bare [dict get $args -jid]]} room]} return
        dict unset JoinHistory $room
    }

    # The windows live's rule reads, as trusted_stamp takes them, for a
    # stanza filed under $chatJid.
    method window {chatJid} {
        dict create chat $chatJid \
            offline $OfflineWindow offline_floor_us $OfflineFloorUs \
            resume $ResumeWindow session_start_us $SessionStartUs \
            resume_floor_us $ResumeFloorUs heard_floor_us $HeardFloorUs \
            join [dict keys $JoinHistory] server_offset_us [$message ServerOffset]
    }

    # ---- a stanza's time -----------------------------------------------

    # The row time of a live stanza (the header): its believed stamp, else now.
    method live {chatJid stanza} {
        set now [tacky::clock microseconds]
        set myJid [$client cget -jid]
        if {$myJid eq ""} { return $now }
        set stamp [$self trusted $chatJid $stanza]
        # A message the history or the flush did not stamp is live, so what
        # it bracketed is over: the room's history has ended, and the server
        # has handed over what it stored while we were away.
        if {$stamp eq ""} {
            set rawFrom [xsearch $stanza -get @from]
            set fromBare [if {[jid valid $rawFrom]} {jid norm [jid bare $rawFrom]}]
            if {[string match {*\?join} $chatJid]} {
                dict unset JoinHistory [jid norm [jid bare [regsub {\?join$} $chatJid {}]]]
            } elseif {$fromBare ne [jid norm [jid bare $myJid]]
                    && [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event -get node] eq ""
                    && ([catch {$client replaying} replayed] || !$replayed)} {
                # A row the call tier kept is no live message. Nor is a PEP
                # notification: the server's delivery of a contact's node
                # (its last item at our presence, beside the flush), not the
                # contact writing. Openfire sends them with no type, so
                # they come this way, and they came before its offline
                # store's messages: the window closed on them and the
                # flushed messages were filed at their arrival, the newest
                # of a contact's under ones the archive dated before them
                # (2026-12-09, test_catchup_e2e.tcl on Openfire).
                $self Close
            }
            return $now
        }
        return $stamp
    }

    # The believed <delay/> alone, in microseconds and never later
    # than now, or "" when the stanza has none; it changes nothing, so a
    # module that reads a stanza before this one does (tacky_omemo, for the
    # time a device was last heard from) asks the same question. The rule is
    # trusted_stamp's, over this module's windows (window).
    method trusted {chatJid stanza} {
        if {[dict exists $stanza room_stamp]} { return [$self CopyStamp $stanza] }
        set myJid [$client cget -jid]
        if {$myJid eq ""} { return "" }
        return [trusted_stamp $stanza [jid bare $myJid] [$self window $chatJid]]
    }

    # A trusted <delay/> written to the second (Prosody's: mod_smacks on a
    # resumed stream, mod_offline) stands for any moment of that second, and
    # read as its first it files what the server queued for us before what
    # we had already read in that second -- the message the drop held back
    # under the one we read just before it, and the chat's last message
    # the older one (2026-12-09, test_catchup_e2e.tcl on Prosody: thirty
    # messages queued for a hibernated session filed above the one read a
    # few hundred milliseconds before the link went silent). What the
    # server queued or stored came after everything this device read
    # before, so the row goes after the chat's newest row of that second,
    # still inside it. $ts is the stamp as `live` took it (on our clock);
    # a stamp with a fraction is taken as it is.
    method withinSecond {chatJid stanza ts} {
        if {![string is entier -strict $ts]} { return $ts }
        set whole 0
        set off [$message ServerOffset]
        if {![string is entier -strict $off]} { set off 0 }
        set raws [lmap d [xsearch $stanza delay -ns urn:xmpp:delay] { xsearch $d -get @stamp }]
        if {[dict exists $stanza room_stamp]} { lappend raws [dict get $stanza room_stamp] }
        foreach raw $raws {
            if {[string first . $raw] >= 0} continue
            set us [ParseTimestamp $raw]
            if {$us ne "" && $us - $off == $ts} { set whole 1; break }
        }
        if {!$whole} { return $ts }
        set newest [$store newestTsBetween $chatJid $ts [expr {$ts + 1000000}]]
        if {$newest eq ""} { return $ts }
        return [expr {min($newest + 1, $ts + 999999)}]
    }

    # The time a MUX channel's service gave its copy of a message (mux.tcl
    # FileMention: `room_stamp`, a key of ours that no XML sets), on our
    # clock: the message is filed at the moment it was said, however long
    # the copy was on its way. "" (now) for a stamp later than now, and for
    # none that can be read.
    method CopyStamp {stanza} {
        set ts [$message FromServerClock [ParseTimestamp [dict get $stanza room_stamp]]]
        if {$ts eq "" || $ts < 0 || $ts > [tacky::clock microseconds]} { return "" }
        return $ts
    }

    # Whether such a copy, given at $ts, is live for all its stamp.
    method copyIsLive {stanza ts} {
        expr {[dict exists $stanza room_stamp] && [tacky::clock microseconds] - $ts < $CopyLiveUs}
    }

    # The moment our server says it first took a stanza it held or routed on:
    # the one <delay/> from our domain, in microseconds of its clock. "" for
    # none, and for more than one, of which one at least is not its own.
    method heldAt {stanza} {
        set myJid [$client cget -jid]
        if {$stanza eq "" || $myJid eq ""} { return "" }
        set domain [string tolower [jid domain $myJid]]
        set stamps {}
        foreach d [xsearch $stanza delay -ns urn:xmpp:delay] {
            if {[string tolower [xsearch $d -get @from]] eq $domain} {
                lappend stamps [ParseTimestamp [xsearch $d -get @stamp]]
            }
        }
        expr {[llength $stamps] == 1 ? [lindex $stamps 0] : ""}
    }

    # Whether a <delay/> on the stanza is our server's (from our domain):
    # the mark of its offline store (XEP-0160) on what it held for us.
    method held {stanza} {
        set myJid [$client cget -jid]
        if {$myJid eq ""} { return 0 }
        set domain [string tolower [jid domain $myJid]]
        foreach by [xsearch $stanza delay -ns urn:xmpp:delay -gather @from] {
            if {[jid valid $by] && [string tolower $by] eq $domain} { return 1 }
        }
        return 0
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_stamps { namespace path [list ::tacky_message {*}[namespace path]] }

# The header's rule as a proc of the stanza, our own bare
# JID and the windows open, so a module with no message module beside it
# asks it too: the call tier's calls (calls.tcl, "The call tier"), which
# keeps windows of its own over the same rule, and judges a propose that
# waited in offline storage longer than a ring by the stamp this module
# would believe. WINDOW is a dict, every key optional:
#   chat              the chat the stanza is filed under, the sender's
#                     bare JID when absent or "" (room?join for a room's)
#   offline           1 while the offline window is open, with
#   offline_floor_us  the previous session's last activity ("" none)
#   resume            1 while the resume window is open, with
#   session_start_us  when the resumed session began, and
#   resume_floor_us   the drop the resume ends ("" for either: none)
#   heard_floor_us    the moment, on our clock, no believed stamp of
#                     either window may precede once moved onto our
#                     clock (the previous stream last heard, less the
#                     margin; "" none)
#   join              the rooms whose join history is still arriving
#   server_offset_us  our server's clock less ours (XEP-0202), "" when
#                     never learnt: a stamp believed is moved onto our
#                     clock by it before the floors weigh it and before
#                     it is answered (the header, "One clock")
# An empty one believes only our own account's stamp on its own stanza.
proc ::tacky_message::trusted_stamp {stanza ownBare {window {}}} {
    set now [tacky::clock microseconds]
    if {$ownBare eq ""} { return "" }
    set w [dict merge {chat "" offline 0 offline_floor_us "" resume 0
        session_start_us "" resume_floor_us "" heard_floor_us "" join {} server_offset_us ""} $window]
    set skew $::tacky_message::ResumeSkewUs
    set off [dict get $w server_offset_us]
    if {![string is wide -strict $off]} { set off 0 }
    set myBare [jid norm [jid bare $ownBare]]
    set domain [string tolower [jid domain $ownBare]]
    set rawFrom [xsearch $stanza -get @from]
    set fromBare [if {[jid valid $rawFrom]} {jid norm [jid bare $rawFrom]}]
    set chatJid [dict get $w chat]
    if {$chatJid eq ""} { set chatJid $fromBare }
    set offline [string is true -strict [dict get $w offline]]
    set offlineFloor [dict get $w offline_floor_us]
    set sessionStart [dict get $w session_start_us]
    set resumeFloor [dict get $w resume_floor_us]
    set heardFloor [dict get $w heard_floor_us]
    set trusted {}
    if {[string match {*\?join} $chatJid]} {
        # Only the MUC module hands in a room chat (?join).
        set room [jid norm [jid bare [regsub {\?join$} $chatJid {}]]]
        if {$room in [dict get $w join]} { lappend trusted $room }
    } else {
        if {$offline} { lappend trusted $domain }
        if {$fromBare eq $myBare} { lappend trusted $myBare }
    }
    # The resumed queue's stamps, from our domain or our bare JID on
    # anyone's stanza, only while the window lasts.
    set resumed {}
    if {[string is true -strict [dict get $w resume]]
            && ![string match {*\?join} $chatJid]} {
        set resumed [list $domain $myBare]
    }
    foreach d [xsearch $stanza delay -ns urn:xmpp:delay] {
        set by [xsearch $d -get @from]
        if {$by eq "" || ![jid valid $by]} continue
        set by [jid norm [jid bare $by]]
        set ts [ParseTimestamp [xsearch $d -get @stamp]]
        # One before 1970 is none the store can keep (it would file the
        # row at the epoch), so it is no stamp, as an unreadable one.
        if {$ts eq "" || $ts < 0} continue
        # The stamp is on the server's clock; the floors, the row times
        # and the ages are on ours.
        set ts [expr {$ts - $off}]
        if {$by ni $trusted} {
            if {$by ni $resumed} continue
            if {$sessionStart ne "" && $ts < $sessionStart - $skew} continue
            if {$resumeFloor ne "" && $ts < $resumeFloor - $skew} continue
            if {$heardFloor ne "" && $ts < $heardFloor} continue
        } elseif {$by eq $domain && $offline
                  && (($offlineFloor ne "" && $ts < $offlineFloor - $skew)
                      || ($heardFloor ne "" && $ts < $heardFloor))} {
            # Before the previous session's last activity, or before
            # its stream was last heard: not the flush's, so a peer's.
            # The next <delay/> may still be.
            continue
        }
        return [expr {min($ts, $now)}]
    }
    return ""
}
