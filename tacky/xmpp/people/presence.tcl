# tacky presence get -acc $jid -jid $bareJid
# tacky presence resources -acc $jid -jid $bareJid
# tacky presence is_online -acc $jid -jid $bareJid
# tacky presence idle -acc $jid -jid $bareJid      -> microseconds, 0: none
#     XEP-0319 (or XEP-0256): when the contact last used the device they
#     used last, across resources; 0 while one available resource reports
#     no idle time, or nothing is online.
# tacky presence own -acc $jid
#     -> {show status priority idle_since follow_mood explicit_status}
# tacky presence set -acc $jid -show available|chat|away|xa|dnd \
#     ?-status TEXT? ?-priority N? ?-follow_mood 0|1?
# tacky presence set_idle -acc $jid -since MICROSECONDS    (0: not idle)
#     XEP-0319: our own <idle since=.../>, sent with our presence from now
#     on; a time in the future is taken as now. Not kept across restarts.
#
# tacky listen presence <Changed> -acc $jid $command
#   -action clear           (all presence wiped on disconnect)
#   -jid $bareJid           (presence changed for specific JID)
#     -show $show -status $text   (the best resource's, or offline/"")
#     -idle_since $us             (the contact's idle time across their
#                                  resources, 0 for none; `idle`)
#   Coalesced under a flood: past 32 changes in 400 ms, a JID's further
#   changes go out as one <Changed> with its state at the time, 400 ms
#   later (up to 2 s while the flood lasts). `get` and `resources` are
#   current all along; the event may lag them, never contradict them.
# tacky listen presence <Own> -acc $jid $command
#   -show $show -status $text -priority $n -idle_since $us -follow_mood 0|1
#                                            (our own presence was set)

if 0 {
    tacky_presence - tracks 1-1 contact availability per resource:
    show/status/priority, XEP-0319 idle time (XEP-0256's from an older
    client), XEP-0115 client details.

    In-memory only — presence is ephemeral (re-received on every reconnect).
    Trusts the server for presence authorization — any presence stanza
    delivered by the server is tracked. A contact's XEP-0153 photo hash
    (vcard-temp:x:update) is handed to the avatar module, which fetches the
    vCard only when the hash is new and no PEP avatar outranks it; a
    XEP-0319 idle time in the future is taken as now.

    Our own presence carries <x xmlns='vcard-temp:x:update'/> always
    (XEP-0153 §4.1): with <photo/> holding our vCard photo's hash once the
    vCard module has read or written the vCard this session (ownPhoto), and
    empty before that, which says "not ready to say" (§4.2: another device
    may have changed the photo while we were away, so a hash from an earlier
    session is not said; since 1.3.0). A change of the hash, and the first
    answer of a session, send our presence again. Our own XEP-0319 <idle/>
    rides with it once set_idle set one.

    The rooms we are in get the same (muc/ownpresence.tcl OwnStanza, from RoomChildren):
    show, status, idle, caps and the photo hash, sent again to each room
    whenever our presence changes (muc listens to <Own>).

    A fresh session (<Ready>, not a resume) forgets every contact's
    presence first, as a disconnect does (RFC 6121 §4.3.2: a server need not
    say who went offline while we had no session), with <Changed> -action
    clear when anything was tracked; the new session's presences fill it
    again.

    Our own presence is the exception to "in-memory only": `set` keeps the
    show, the status text and the priority per client and in the account's
    settings (presence_show, presence_status, presence_priority), so a
    restart comes back up as it was left. The client sends it at bind
    (client.tcl OnBound, through ownStanza) and `set` sends it again on a
    live stream; a resumed stream keeps the server's copy.

    The two-tier store (client.tcl, "the call tier"): a call-tier client's
    own store is a throwaway and the account's settings are shut with the
    main tier, yet it binds and says our presence as the full tier does --
    the session a locked phone or a sleeping desktop keeps up for its calls.
    So the own presence is kept in accounts.db as well, module_state
    presence/own of the account's row there, under K1: {1 show status
    priority follow_mood sent}, `sent` being the status the last presence
    carried (the mood's text while it follows the mood, which the call tier,
    with no mood module, cannot work out). Either tier writes it with every
    change; the call tier takes it at construction, and so does a full
    client, over its own settings, for a `set` made in the call tier
    meanwhile, and writes it out when there is none yet. Without it the
    call tier came up a plain available, and every session it bound -- or
    the idle time the locked page sends -- turned an away chosen here into
    online.

    The status follows the account's mood (XEP-0107, mood.tcl) by default:
    a mood is account-wide while presence is per resource, so each client
    puts the mood's text (or its value in words) in its own <status/> for
    the contacts whose clients read no mood, and an empty one when there is
    no mood. With no mood (or one with neither text nor a named value) the
    activity's text or its words follow instead (XEP-0108, activity.tcl).
    Our mood or activity changing -- published here or by another of our
    devices -- sends our presence again (moodChanged); <show/> and the
    priority stay as they are. `set -status TEXT` makes the status explicit
    and stops the following (follow_mood 0) unless -follow_mood 1 comes
    with it; `set -follow_mood 1` goes back to the mood. The flag is kept
    in presence_follow_mood; an account that never set it follows the mood
    when its stored status is empty and keeps its explicit status
    otherwise, so a status set before moods were followed is not lost.
    `own` and <Own> say the status sent (`status`), whether it follows the
    mood, and the explicit text kept for when it does not.

    Usage:
        Instantiated by Client, not directly.
        $client presence get -jid $bareJid        - best-resource presence dict
        $client presence resources -jid $bareJid  - full resource dict
        $client presence is_online -jid $bareJid   - 1/0
        $client presence own                      - {show status priority ...}
        $client presence set -show S ?-status T? ?-priority N? ?-follow_mood B?
        $client presence moodChanged              - our mood or activity moved
        $client presence ownStanza                - the <presence/> to send
        $client presence RoomChildren ?-show S? ?-status T?
                                                  - what a room presence of ours
                                                    carries (muc OwnStanza)
        $client presence resend                   - our presence again (new caps)

    Events (via $client emit presence ...):
        <Changed> -action clear                   - all presence wiped on disconnect
        <Changed> -jid <bare-jid> -show -status   - presence changed for a specific JID
        <Own> -show -status -priority             - our own presence was set

    Coalescing <Changed> -jid: a transport (telegabber) logs in with its
    whole roster flapping, 10,000 presences and more, and a <Changed> per
    stanza was a frame to the host and a chat list row rebuilt per stanza.
    While the changes are few they go out as they happen, which is what an
    open chat's header wants; past BurstMax of them inside BurstWindowMs
    (counted over every JID, so one contact flapping fast counts as a
    flood too) the changed JIDs are only noted, and a timer says each of
    them once with the state it then has: a contact that flapped twenty
    times in the window is one event. A flood that goes on past the flush
    is coalesced again, the flush's delay doubling up to FlushMaxMs, and
    it falls back to as-it-happens once a flush finds fewer than BurstMax
    changes folded. A timer and not `after idle`: the event queue is
    never empty during a flood. Presence itself (`get`, `resources`,
    `is_online`) is never deferred, only the word that it moved, and a
    disconnect drops whatever was still to be said: its `-action clear`
    covers every JID.
}

tacky::type tacky_presence {
    variable client
    # bareJid -> dict(resource -> {show status priority idle_since caps_node caps_ver})
    variable Presence -array {}

    # Cap on resources tracked per bare JID; new ones past it are dropped.
    typevariable MaxResources 50

    # Bare JIDs tracked that nothing vouches for (not our own, not in the
    # roster, not a room muc knows): anyone can address a directed presence
    # to us, and each JID was a Presence entry and a <Changed> for the life
    # of the session. Past MaxStrangers a new
    # one is not tracked; one already tracked goes on as before, and one
    # leaves the count when it goes unavailable. 256 leaves room for the
    # strangers a session meets in earnest (a call's peer that sent its
    # presence before it was added); a roster of any size is not counted.
    variable Strangers -array {}
    typevariable MaxStrangers 256

    # The shows RFC 6121 §4.7.2.1 allows, `available` standing for none.
    typevariable Shows {available chat away xa dnd}

    # Our own presence: what `set` was last given, loaded from the account's
    # settings when the client is built.
    variable Own {show available status "" priority 0 follow_mood 1}

    option -client -readonly yes

    # full or call: the client's tier, read once.
    variable Tier full
    # The call tier's copy as last read or written here (KeepCallCopy), "" for
    # none; and, in the call tier, the status it says the full tier sent.
    variable CopyKept ""
    variable KeptSent ""
    typevariable CALL_KEY own

    constructor args {
        $self configurelist $args
        set client $options(-client)
        catch {set Tier [$client tier]}
        set Own [$self LoadOwn]
        $self AdoptCallCopy
        $client caps addFeature urn:xmpp:idle:1
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self <CapsResolved> [mymethod OnCapsResolved]
        # A set made while the link was down reaches the server at the
        # bind of a fresh stream (client.tcl OnBound) -- and a resumed
        # stream has no bind, so it goes out here instead.
        # Only then: a resume with nothing set keeps the server's copy.
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self <Ready> [mymethod OnReady]
    }

    # Whether `set` changed the own presence while no stream was up.
    variable OwnDirty 0

    # XEP-0153: our vCard photo's hash, once the vCard module has read or
    # written it this session ("" for no photo); PhotoKnown 0 until then,
    # and again at every fresh session (OnReady). From 1.2.0 to 1.2.25 the
    # last session's hash was kept (from 2026-11-03 in the store too) and
    # said at the bind, which saved the presence the vCard's answer sends a
    # second later; but
    # §4.2 says a client MUST NOT advertise a hash it has not checked this
    # session (another device may have changed the photo meanwhile), so the
    # bind says "not ready" again.
    variable PhotoKnown 0
    variable PhotoHash ""

    # XEP-0319: when we went idle, in microseconds; 0 when we are not.
    variable IdleSince 0

    method OnResumed {args} {
        if {!$OwnDirty} return
        set OwnDirty 0
        $client write [$self ownStanza]
    }

    # A fresh session (or a stream adopted from the call tier): the bind
    # sends the stored presence (client.tcl InitialPresence) after the
    # <Ready> subscribers. What the last session knew of the contacts is
    # dropped first (the header), and our photo's hash waits for this
    # session's vCard.
    method OnReady {args} {
        set OwnDirty 0
        set PhotoKnown 0
        if {[array size Presence] || [array size Strangers] || [dict size $Pending]} {
            $self OnDisconnect
        }
    }

    destructor {
        tacky::clock after cancel $FlushTimer
        catch {$client bus unsubscribe $self}
    }

    method OnDisconnect {args} {
        array unset Presence *
        array unset Strangers *
        $self DropPending
        $client emit presence <Changed> -action clear
    }

    method OnCapsResolved {args} {
        set bareJid [jid norm [jid bare [dict get $args -jid]]]
        if {[info exists Presence($bareJid)]} {
            $self Changed $bareJid
        }
    }

    # -- coalescing <Changed> (see the header) ------------------------------

    # As they happen while there are at most BurstMax in BurstWindowMs.
    typevariable BurstMax 32
    typevariable BurstWindowMs 400
    # A noted JID is said this long after the burst overflowed, the delay
    # doubling while the flood goes on, to at most FlushMaxMs.
    typevariable FlushMaxMs 2000

    # The current window: when it began and the changes said in it.
    variable BurstStart 0
    variable BurstCount 0
    # The JIDs whose change is still to be said (a dict, kept in arrival
    # order), the timer that says them, its delay, and how many changes
    # were folded into them since the last flush.
    variable Pending {}
    variable FlushTimer ""
    variable FlushDelay 400
    variable Folded 0

    # A JID's presence moved: say so now, or note it for the flush.
    method Changed {bareJid} {
        if {$FlushTimer eq ""} {
            set now [tacky::clock milliseconds]
            if {$now - $BurstStart >= $BurstWindowMs} {
                set BurstStart $now
                set BurstCount 0
            }
            if {$BurstCount < $BurstMax} {
                incr BurstCount
                $self EmitChanged $bareJid
                return
            }
            set FlushTimer [tacky::clock after $FlushDelay [mymethod FlushChanged]]
        }
        dict set Pending $bareJid 1
        incr Folded
    }

    # The timer: one <Changed> per noted JID, with its state now. When as
    # many changes were folded as make a burst, the flood is still on and
    # the next ones are noted at once, for a flush twice as far off.
    method FlushChanged {} {
        set FlushTimer ""
        set jids [dict keys $Pending]
        set Pending {}
        if {$Folded >= $BurstMax} {
            set FlushDelay [expr {min($FlushDelay * 2, $FlushMaxMs)}]
            set FlushTimer [tacky::clock after $FlushDelay [mymethod FlushChanged]]
        } else {
            set FlushDelay $BurstWindowMs
            set BurstStart [tacky::clock milliseconds]
            set BurstCount 0
        }
        set Folded 0
        foreach bareJid $jids {
            if {[catch {$self EmitChanged $bareJid} err]} {
                jlog error "presence: <Changed> for $bareJid failed: $err"
            }
        }
    }

    # How many JIDs have a change still to be said (tests, diagnostics).
    method pendingChanged {} {
        dict size $Pending
    }

    method DropPending {} {
        tacky::clock after cancel $FlushTimer
        set FlushTimer ""
        set Pending {}
        set Folded 0
        set FlushDelay $BurstWindowMs
        set BurstStart 0
        set BurstCount 0
    }

    # <Changed> carries the best resource's show and status beside the JID,
    # so a host drawing a header needs no `get` round trip after it.
    method EmitChanged {bareJid} {
        set best [$self get -jid $bareJid]
        $client emit presence <Changed> -jid $bareJid \
            -show [dict get $best show] -status [dict get $best status] \
            -idle_since [$self IdleOf $bareJid]
    }

    # The contact's own idle time (XEP-0319, or XEP-0256 from an older
    # client), across their resources: the device used last decides. A
    # resource available (or free for chat) that reports no idle time
    # could be in use right now, so it makes the contact 0 -- not idle,
    # their presence says it all; otherwise the newest idle time any
    # resource reports, 0 when none does or nothing is online.
    method IdleOf {bareJid} {
        if {![info exists Presence($bareJid)]} { return 0 }
        set newest 0
        dict for {res info} $Presence($bareJid) {
            set idle [dict get $info idle_since]
            if {$idle == 0} {
                if {[dict get $info show] in {available chat}} { return 0 }
                continue
            }
            if {$idle > $newest} { set newest $idle }
        }
        return $newest
    }

    # tacky presence idle -acc $jid -jid $bareJid -> microseconds, 0 for none
    tackymethod idle {args} {
        $self IdleOf [jid norm [dict get $args -jid]]
    }

    # -- our own presence -------------------------------------------------

    # The stored own presence, or the default for a key that is unset or
    # unreadable: a value the settings never held is `available`, "" and 0.
    method LoadOwn {} {
        set show ""
        catch {set show [$client setting get -key presence_show]}
        if {$show ni $Shows} { set show available }
        set status ""
        catch {set status [$client setting get -key presence_status]}
        set priority ""
        catch {set priority [$client setting get -key presence_priority]}
        if {![::tacky::xmpp::isint $priority]
                || $priority < -128 || $priority > 127} {
            set priority 0
        }
        set follow ""
        catch {set follow [$client setting get -key presence_follow_mood]}
        if {![string is boolean -strict $follow]} {
            set follow [expr {$status eq ""}]
        }
        return [dict create show $show status $status priority $priority \
            follow_mood [expr {$follow ? 1 : 0}]]
    }

    # The <status/> we send: the mood's text while the status follows the
    # mood (with no mood, the activity's: activity.tcl), the explicit one
    # otherwise.
    method StatusSent {} {
        if {[dict get $Own follow_mood]} {
            if {$Tier eq "call"} { return $KeptSent }
            set text ""
            catch {set text [$client mood ownStatus]}
            if {$text eq ""} { catch {set text [$client activity ownStatus]} }
            return $text
        }
        return [dict get $Own status]
    }

    # The mood module's word that our own mood changed: our presence goes
    # out again when the status it sends moved.
    method moodChanged {} {
        if {![dict get $Own follow_mood]} return
        if {[$self StatusSent] eq $LastStatus} return
        $self SendOwn
    }

    # The status the last own presence carried, or would have (SendOwn).
    variable LastStatus {}


    # {show status priority}: what we tell the server, or would if the
    # stream were up.
    tackymethod own {args} {
        return [dict create show [dict get $Own show] status [$self StatusSent] \
            priority [dict get $Own priority] idle_since $IdleSince \
            follow_mood [dict get $Own follow_mood] explicit_status [dict get $Own status]]
    }

    # set -show available|chat|away|xa|dnd ?-status TEXT? ?-priority N?
    #     ?-follow_mood 0|1?
    # An omitted -status or -priority keeps the current one; -status ""
    # clears the text. A -status given makes it the explicit one and stops
    # the status following the mood, unless -follow_mood comes with it;
    # -follow_mood alone switches the following (the header). Kept in the account's settings, sent at once when
    # the stream is up (the bind sends it otherwise), and announced as
    # <Own> either way so every host view of "me" moves together.
    tackymethod set {args} {
        set show [dict getdef $args -show [dict get $Own show]]
        if {$show ni $Shows} {
            error "presence set: -show must be one of {$Shows}, got \"$show\""
        }
        set status [dict getdef $args -status [dict get $Own status]]
        set priority [dict getdef $args -priority [dict get $Own priority]]
        if {![::tacky::xmpp::isint $priority]
                || $priority < -128 || $priority > 127} {
            error "presence set: -priority must be an integer in -128..127,\
                got \"$priority\""
        }
        set follow [dict get $Own follow_mood]
        if {[dict exists $args -follow_mood]} {
            set follow [dict get $args -follow_mood]
            if {![string is boolean -strict $follow]} {
                error "presence set: -follow_mood must be a boolean, got \"$follow\""
            }
            set follow [expr {$follow ? 1 : 0}]
        } elseif {[dict exists $args -status]} {
            set follow 0
        }
        set Own [dict create show $show status $status priority $priority follow_mood $follow]
        $self PersistOwn
        $self SendOwn
        return
    }

    method PersistOwn {} {
        foreach {key field} {presence_show show presence_status status
                presence_priority priority presence_follow_mood follow_mood} {
            $client setting set -key $key -value [dict get $Own $field]
        }
    }

    # -- the call tier's copy (the header's "The two-tier store") ----------

    # The construction's read of the copy: taken where it is, written out
    # from the settings where it is not (a full client of an older store).
    method AdoptCallCopy {} {
        lassign [::tacky::callinbox::client_store $client] cs acc
        if {$cs eq ""} return
        set copy ""
        if {[catch {$cs module_get_text $acc presence $CALL_KEY} copy]} {
            jlog warn "presence: the call tier's copy of our presence was not read: $copy"
            return
        }
        if {[llength $copy] == 6 && [lindex $copy 0] eq "1"} {
            lassign $copy _ show status priority follow sent
            if {$show in $Shows && [::tacky::xmpp::isint $priority]
                    && $priority >= -128 && $priority <= 127
                    && $follow in {0 1}} {
                set CopyKept $copy
                set KeptSent $sent
                set own [dict create show $show status $status                     priority $priority follow_mood $follow]
                if {$own ne $Own} {
                    set Own $own
                    if {$Tier ne "call"} { $self PersistOwn }
                }
                return
            }
        }
        if {$Tier ne "call"} { $self KeepCallCopy }
    }

    # Write the copy where it moved: the own presence as `set` left it and
    # the status our presence carries.
    method KeepCallCopy {} {
        lassign [::tacky::callinbox::client_store $client] cs acc
        if {$cs eq ""} return
        set copy [list 1 [dict get $Own show] [dict get $Own status] \
            [dict get $Own priority] [dict get $Own follow_mood] [$self StatusSent]]
        if {$copy eq $CopyKept} return
        if {[catch {
            $cs commit [list [::tacky::core::storage::op_module_put_text \
                $acc presence $CALL_KEY $copy]]
        } err]} {
            jlog warn "presence: the call tier's copy of our presence was not written: $err"
            return
        }
        set CopyKept $copy
    }

    # Write the own presence now when the stream is up, else at the bind
    # or the resume, and announce <Own>.
    method SendOwn {} {
        if {[$client conn state] eq "connected"} {
            set OwnDirty 0
            $client write [$self ownStanza]
        } else {
            set OwnDirty 1
        }
        set LastStatus [$self StatusSent]
        $self KeepCallCopy
        $client emit presence <Own> \
            -show [dict get $Own show] -status $LastStatus \
            -priority [dict get $Own priority] -idle_since $IdleSince \
            -follow_mood [dict get $Own follow_mood]
    }

    # set_idle -since MICROSECONDS: our XEP-0319 idle time, 0 for none. A
    # time in the future is now: nobody went idle later than this moment.
    tackymethod set_idle {args} {
        set since [dict getdef $args -since 0]
        if {![::tacky::xmpp::isint $since] || $since < 0} {
            error "presence set_idle: -since must be microseconds since the epoch, or 0"
        }
        set now [tacky::clock microseconds]
        if {$since > $now} { set since $now }
        # The wire's stamp has whole seconds.
        set since [expr {$since / 1000000 * 1000000}]
        if {$since == $IdleSince} return
        set IdleSince $since
        $self SendOwn
        return
    }

    # The vCard module's word on our photo (XEP-0153 §4.1): the hash of the
    # PHOTO it read or wrote, "" for none. A change goes out at once.
    method ownPhoto {hash} {
        if {$PhotoKnown && $hash eq $PhotoHash} return
        set PhotoKnown 1
        set PhotoHash $hash
        $self SendOwn
    }

    # Our presence again without anything of ours set having changed: the
    # caps (XEP-0115 §6.1, caps OnDiscoChanged). Written on a live stream
    # (the client's write drops one the stream carries already), else at
    # the resume; a fresh bind sends it anyway. The rooms hear of it on
    # their own (muc listens to <DiscoChanged>).
    method resend {} {
        if {[$client conn state] eq "connected"} {
            $client write [$self ownStanza]
        } else {
            set OwnDirty 1
        }
    }

    # The <presence/> that says who we are: <show/> unless available,
    # <status/> when there is text, <priority/> only when not 0 (modern
    # XMPP leaves it out: every device gets every message; RFC 6121 4.7.2.3
    # makes an absent one 0), and the caps node
    # (XEP-0115) the bare bind presence always carried.
    method ownStanza {} {
        set status [$self StatusSent]
        set LastStatus $status
        $self KeepCallCopy
        set priority [dict get $Own priority]
        # <priority/> after <show/> and <status/>, as it always went.
        set head {}
        set tail {}
        foreach child [$self RoomChildren] {
            if {[dict get $child tag] in {show status}} {
                lappend head $child
            } else {
                lappend tail $child
            }
        }
        j presence {
            foreach child_ $head { j #as-is $child_ }
            if {$priority != 0} { j priority -body $priority }
            foreach child_ $tail { j #as-is $child_ }
        }
    }

    # The children of our presence that a room hears too (ownpresence.tcl
    # OwnStanza, the join's presence among them): <show/> unless available,
    # <status/> when there is text, the caps (XEP-0115 §8.3: directed
    # presence carries the same), the XEP-0153 update (§4.1) and our
    # XEP-0319 idle time. -show and -status replace ours (a room's own
    # `muc status`); no <priority/>, which means nothing to a room.
    method RoomChildren {args} {
        set show [dict getdef $args -show [dict get $Own show]]
        if {$show eq ""} { set show available }
        set status [if {[dict exists $args -status]} {dict get $args -status} else {$self StatusSent}]
        set out {}
        if {$show ne "available"} { lappend out [j show -body $show] }
        if {$status ne ""} { lappend out [j status -body $status] }
        lappend out [$client caps cNode]
        set caps2 [$client caps c2Node]
        if {$caps2 ne ""} { lappend out $caps2 }
        if {$PhotoKnown} {
            lappend out [j x -ns vcard-temp:x:update { j photo -body $PhotoHash }]
        } else {
            lappend out [j x -ns vcard-temp:x:update]
        }
        if {$IdleSince > 0} {
            lappend out [j idle -ns urn:xmpp:idle:1 -since [clock format \
                [expr {$IdleSince / 1000000}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]]
        }
        return $out
    }

    # Returns best-resource presence, or the offline shape if none are known.
    tackymethod get {args} {
        set bareJid [jid norm [dict get $args -jid]]
        if {![info exists Presence($bareJid)]} {
            return [Offline]
        }
        set resDict $Presence($bareJid)
        # A found flag, not an empty bestRes: a gateway or a component
        # (<presence from='gateway.example'/>) is online on the empty
        # resource, which an empty name would read as nothing found.
        set found 0
        set bestPri -129
        dict for {res info} $resDict {
            set pri [dict get $info priority]
            if {$pri > $bestPri} {
                set bestPri $pri
                set bestRes $res
                set found 1
            }
        }
        if {!$found} {
            return [Offline]
        }
        return [$self Entry [dict get $resDict $bestRes] [FullJid $bareJid $bestRes]]
    }

    # Returns dict(resource -> presence), or {}
    tackymethod resources {args} {
        set bareJid [jid norm [dict get $args -jid]]
        if {![info exists Presence($bareJid)]} {
            return {}
        }
        set result {}
        dict for {res info} $Presence($bareJid) {
            dict set result $res [$self Entry $info [FullJid $bareJid $res]]
        }
        return $result
    }

    # The caps a resource online now names in its presence (caps peerKey's
    # key), resolved or not; "" for one that names none or is not online.
    method capsVer {full} {
        set bare [jid norm [jid bare $full]]
        set res [jid resource $full]
        if {![info exists Presence($bare)] || ![dict exists $Presence($bare) $res]} { return "" }
        return [dict get $Presence($bare) $res caps_ver]
    }

    proc Offline {} {
        return {show offline status "" priority 0 idle_since 0 client_form "" client {}}
    }

    proc FullJid {bare res} {
        if {$res eq ""} {string cat $bare} else {string cat "$bare/$res"}
    }

    # Public shape of one stored resource, $fullJid's: what its caps hash
    # resolved to, or what it answered of itself for a hash we do not do
    # (caps JidOnly).
    method Entry {info {fullJid ""}} {
        set ver [dict get $info caps_ver]
        set disco [$client caps discoFor $ver $fullJid]
        if {$disco eq ""} {
            set clientInfo {}
        } else {
            set clientInfo [dict merge \
                [dict create node [dict get $info caps_node] ver $ver] $disco]
        }
        # client_form: the client identity's type from its caps (pc, phone,
        # tablet, web, ...) so a client can draw a device glyph beside the
        # resource; "" until the caps are resolved.
        set form ""
        if {$clientInfo ne "" && [dict exists $clientInfo type]} {
            set form [dict get $clientInfo type]
        }
        return [dict create \
            show [dict get $info show] \
            status [dict get $info status] \
            priority [dict get $info priority] \
            idle_since [dict get $info idle_since] \
            client_form $form \
            client $clientInfo]
    }

    # The bare JIDs with a resource available.
    method OnlineJids {} { array names Presence }

    # Returns 1 if any resource is available, 0 otherwise
    tackymethod is_online {args} {
        set bareJid [jid norm [dict get $args -jid]]
        info exists Presence($bareJid)
    }

    # Our own bare JID, a roster item of any subscription, or a room the
    # muc module knows.
    method Vouched {bare} {
        if {$bare eq [$client bare]} { return 1 }
        if {![catch {$client roster subscription -jid $bare} sub] && $sub ne ""} { return 1 }
        if {![catch {$client muc IsKnown $bare} known] && $known} { return 1 }
        return 0
    }

    method OnPresence {stanza} {
        set from [xsearch $stanza -get @from]
        if {$from eq ""} return

        set type_ [xsearch $stanza -get @type]

        # An error presence reports a delivery failure, not an online resource.
        if {$type_ eq "error"} return

        # A room occupant's presence (XEP-0045: room@service/nick carrying
        # <x xmlns='muc#user'/>) is the muc module's, already handled. Read
        # here it made every occupant a "device" of the room: a big room
        # reached the cap and logged a dropped occupant per join
        # (xsf@muc.xmpp.org), the room's chat list row got a
        # presence dot from its busiest occupant, and <Changed> for the
        # room went out on every join and leave.
        if {[llength [xsearch $stanza x -ns http://jabber.org/protocol/muc#user]]} return

        set bare [jid norm [jid bare $from]]
        set resource [jid resource $from]
        # A device of ours went, or is there anew: what it still owes an
        # answer to is over (messages/mds.tcl).
        if {$resource ne "" && $bare eq [jid norm [jid bare [$client cget -jid]]]} {
            $client bus publish presence:<OwnDevice> -resource $resource
        }

        if {$type_ eq "unavailable"} {
            if {[info exists Presence($bare)]} {
                if {$resource ne ""} {
                    set d $Presence($bare)
                    dict unset d $resource
                    if {[dict size $d] == 0} {
                        unset Presence($bare)
                        unset -nocomplain Strangers($bare)
                    } else {
                        set Presence($bare) $d
                    }
                } else {
                    unset Presence($bare)
                    unset -nocomplain Strangers($bare)
                }
            }
        } else {
            # Available presence
            set show [xsearch $stanza show -get body]
            if {$show eq ""} { set show "available" }
            set status [xsearch $stanza status -get body]
            # RFC 6121 §4.7.2.3: an xs:byte.  Anything else is 0, the
            # default, rather than a string where the wire promises an int.
            set priority [string trim [xsearch $stanza priority -get body]]
            if {![regexp {^[+-]?[0-9]{1,3}$} $priority]
                    || [scan $priority %d priority] != 1
                    || $priority < -128 || $priority > 127} {
                set priority 0
            }

            set since [xsearch $stanza idle -ns urn:xmpp:idle:1 -get @since]
            set idle [expr {$since ne "" ? [ParseTimestamp $since] : ""}]
            if {$idle eq ""} { set idle 0 }
            # XEP-0256, which XEP-0319 replaced and older clients still
            # send: seconds since the last interaction, as of this stanza.
            if {$idle == 0} {
                set secs [xsearch $stanza query -ns jabber:iq:last -get @seconds]
                if {[string is digit -strict $secs] && [string length $secs] <= 10 && $secs > 0} {
                    set idle [expr {[tacky::clock microseconds] - $secs * 1000000}]
                }
            }
            # Nobody went idle in the future: a peer's clock ahead of ours
            # (or a lie) is taken as now.
            set now [tacky::clock microseconds]
            if {$idle > $now} { set idle $now }

            # The caps the caps module reads: XEP-0390's hash before
            # XEP-0115's ver (caps peerKey).
            if {[catch {$client caps peerKey $stanza} key]} {
                set capsNs http://jabber.org/protocol/caps
                set key [list [xsearch $stanza c -ns $capsNs -get @node] \
                    [xsearch $stanza c -ns $capsNs -get @ver]]
            }
            set info [dict create show $show status $status priority $priority \
                idle_since $idle \
                caps_node [lindex $key 0] \
                caps_ver [lindex $key 1]]

            if {![info exists Presence($bare)]} {
                if {![$self Vouched $bare]} {
                    if {[array size Strangers] >= $MaxStrangers} {
                        jlog debug "presence: $MaxStrangers strangers tracked; not tracking $bare"
                        return
                    }
                    set Strangers($bare) 1
                }
                set Presence($bare) [dict create $resource $info]
            } else {
                if {![dict exists $Presence($bare) $resource]
                    && [dict size $Presence($bare)] >= $MaxResources} {
                    jlog debug "presence: $bare at resource cap\
                        ($MaxResources); dropping $resource"
                    return
                }
                dict set Presence($bare) $resource $info
            }
            # XEP-0153: a contact's photo hash. A room's and its occupants'
            # are muc's (a room's own avatar presence comes from its bare
            # JID, with no muc#user to tell it apart here), and a stranger's
            # fetches nothing: no vCard request on the word of anyone who
            # can address a presence to us.
            if {[llength [xsearch $stanza x -ns vcard-temp:x:update]]
                    && ![$client muc IsKnown $bare]
                    && ($bare eq [$client bare]
                        || [$client roster subscription -jid $bare] in {to from both})} {
                $client avatar OnVCardPresence $bare $stanza
                # A moved hash: a profile held from vcard-temp is asked again.
                $client vcard PhotoHash $bare $stanza
            }
        }

        $self Changed $bare
    }
}
