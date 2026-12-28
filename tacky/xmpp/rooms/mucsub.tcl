if 0 {
    tacky_mucsub - ejabberd's MUC/Sub (urn:xmpp:mucsub:0).

    A user subscribes to a room and is sent its traffic without being in it:
    no presence, no join, so a phone that sleeps does not leave and rejoin
    its groups, the room's messages land in the user's own archive (MAM)
    and push works for them. That is what makes always-on groups possible
    on ejabberd. The room wraps each thing it sends as a pubsub event
    (http://jabber.org/protocol/pubsub#event) on one of the nodes
    urn:xmpp:mucsub:nodes:<name>; the inner stanza is the room's as a
    joined occupant would get it.

    Tacky API:
        tacky mucsub supported -acc $acc -jid $jid -command $cb ?-onerror $ecb?
            -> 0|1, whether the room (or a service) advertises the feature
        tacky mucsub subscribe -acc $acc -jid $room -nick $nick
                ?-password $pw? ?-events {messages subject ...}? -command $cb ?-onerror $ecb?
        tacky mucsub unsubscribe -acc $acc -jid $room -command $cb ?-onerror $ecb?
        tacky mucsub subscriptions -acc $acc -command $cb ?-onerror $ecb?
            -> {{jid J nick N events {...}} ...}, after asking the server
        tacky mucsub subscribers -acc $acc -jid $room -command $cb ?-onerror $ecb?
            -> {{jid J nick N events {...}} ...}, the room's (for its admins)
        tacky mucsub subscribe_user -acc $acc -jid $room -user_jid $u -nick $n ...
        tacky mucsub unsubscribe_user -acc $acc -jid $room -user_jid $u ...
        tacky mucsub subscribed -acc $acc -jid $room
            -> 0|1, whether the room is among the stored subscriptions
        tacky mucsub nick -acc $acc -jid $room          (internal)
            -> the nick we subscribed with, "" when not subscribed
        tacky mucsub rooms -acc $acc                    (internal)
            -> the bare JIDs of the stored subscriptions, sorted
        muc.tcl asks these as `$client mucsub nick -jid $room` and
        `$client mucsub rooms`.

    Events:
        <Subscribed> -jid $room -nick $nick -events $events
        <Unsubscribed> -jid $room -reason requested|removed|server|<muc's>
        <SubscriberChanged> -jid $room -user_jid $u -nick $n -subscribed 0|1
        <Changed> -jid $room
            A stored row was added, replaced (by the reconcile) or dropped,
            whatever the cause: one event for a listener (chatlist, on the
            bus as mucsub:<Changed>) that only needs to re-read the room.

    The subscriptions are kept as module state `mucsub` in the account's
    store, one row per room ("nick N events {...}"), so a room's traffic is
    believed only from a room we subscribed to, across restarts. The server
    is the truth: after each connect's domain walk (search <Services>) the
    module asks every conference service of the domain for the account's
    subscriptions and replaces its rows on that service with the answer.
    A room's moderator may subscribe anybody, unasked, so one it lists that
    nothing else of the account speaks for is no room of ours yet: it comes
    as an invitation (Unasked).

    A subscription follows our nick: joined under another nick than the
    subscription's, or after a nick change of ours in the room, the room
    is subscribed to again under the new one, its nodes kept (FollowNick);
    not on a MUX service, where the nick is the room's.

    What the events carry goes where a joined room's would: messages to
    `message OnSubscribedRoomMessage $room $inner`, the subject to
    `muc OnSubscribedSubject`, affiliations and presence to
    `muc OnSubscribedPresence`, configuration to `muc OnSubscribedConfig`.
    muc.tcl tells this module of a room that is gone (destroyed, or we were
    kicked or banned) with `mucsub OnRoomGone $room $reason`.
}

tacky::type tacky_mucsub {
    typevariable NS urn:xmpp:mucsub:0
    typevariable NS_EVENT http://jabber.org/protocol/pubsub#event
    typevariable NODE_PREFIX urn:xmpp:mucsub:nodes:
    # The nodes ejabberd has. The page's own example names the presence node
    # "presences" where its list says "presence"; an event on either is
    # taken, a subscription asks for the listed one.
    typevariable NODES {presence messages affiliations subscribers config subject system}
    # What a subscription asks for when the caller names nothing: all the
    # room says, but not every occupant's presence, which is the traffic a
    # sleeping phone subscribes to avoid.
    typevariable DEFAULT_EVENTS {messages subject affiliations config system subscribers}

    variable client
    # room -> {nick N events {...}}, the store's rows, read once per client.
    variable Subs -array {}
    variable Loaded 0
    # room -> how many subscribe requests to it are unanswered. The room
    # announces our own subscription on its subscribers node before it
    # answers the IQ, and that event is ours, not a stranger's.
    variable Subscribing -array {}
    # room -> the subscribe calls waiting for our join to it to end
    # (Deferred): each one's argument list, in order.
    variable Deferred -array {}
    # room -> {token onerror ...}: the subscribes out to it, for
    # ChallengedSubscribe to fail; token -> 1 once failed so, its late
    # answer then ignored.
    variable SubWaiting -array {}
    variable SubFailed -array {}
    variable SubSeq 0
    # How long a room that challenged a subscribe is not asked again
    # (ChallengedSubscribe): its CAPTCHA is on every subscribe.
    typevariable CAPTCHA_HOLD_SECS 86400
    # Events from a room our rows do not list, on one of the domain's
    # MUC/Sub services (OnUnknown): room -> {at S asking 0|1 held {...}},
    # the stanzas kept (at most UNKNOWN_HELD_MAX) while the service is
    # asked for our subscriptions, at most once per UNKNOWN_ASK_SECS.
    variable Unknown -array {}
    typevariable UNKNOWN_ASK_SECS 300
    typevariable UNKNOWN_HELD_MAX 100
    # Rooms a service lists for us that nothing else of ours names (Wanted):
    # room -> {nick N events {...} asked 0|1}, asked 1 once the user was
    # (Judge). Before that a bookmark may still come, UNASKED_WAIT_MS long.
    variable Unasked -array {}
    variable UnaskedTimer ""
    typevariable UNASKED_WAIT_MS 10000

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # The domain walk each <Ready> starts: only once it is over is the
        # conference service known, and with it whom to ask.
        $client bus subscribe $self search:<Services> [mymethod OnServices]
        # A subscribe held for a join (Deferred) goes once the join ends,
        # whichever way.
        foreach ev {<Joined> <Left> <Destroyed> <Error>} {
            $client bus subscribe $self muc:$ev [mymethod OnJoinEnded $ev]
        }
        # A subscription follows our nick in the room (FollowNick).
        $client bus subscribe $self muc:<NickChanged> [mymethod OnNickChanged]
        # What may speak for a room listed for us.
        foreach ev {bookmarks:<Changed> muc:<Joined>} { $client bus subscribe $self $ev [mymethod OnMaybeWanted] }
    }

    destructor {
        catch {$client bus unsubscribe $self}
        if {$UnaskedTimer ne ""} { tacky::clock after cancel $UnaskedTimer }
    }

    # -- the store ----------------------------------------------------------

    method Load {} {
        if {$Loaded} return
        array unset Subs
        foreach {room value} [[$client store] module_prefix [$client account_id] mucsub] {
            set row [encoding convertfrom utf-8 $value]
            if {[catch {dict get $row nick} nick] || [catch {dict get $row events} events]} continue
            set Subs($room) [dict create nick $nick events $events]
        }
        set Loaded 1
    }

    method Put {room nick events} {
        $self Load
        set Subs($room) [dict create nick $nick events $events]
        unset -nocomplain Unasked($room)
        [$client store] commit [list \
            [::tacky::core::storage::op_module_put_text [$client account_id] mucsub $room $Subs($room)] \
            [::tacky::core::storage::op_module_delete [$client account_id] mucsub no:$room]]
        $client emit mucsub <Changed> -jid $room
    }

    method Drop {room} {
        $self Load
        if {![info exists Subs($room)]} { return 0 }
        unset Subs($room)
        [$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] mucsub $room]]
        $client emit mucsub <Changed> -jid $room
        return 1
    }

    method Rows {} {
        $self Load
        set out {}
        foreach room [lsort [array names Subs]] {
            lappend out [dict create jid $room {*}$Subs($room)]
        }
        return $out
    }

    # -- methods ------------------------------------------------------------

    # Whether $jid (a room, or a service) says urn:xmpp:mucsub:0 in its
    # disco#info: a service from the domain walk, a room muc has asked
    # already from its answer, anything else asked now.
    method supported {args} {
        array set opts {-jid "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client mucsub supported $opts(-command) $opts(-onerror)]
        set jid [RoomJid $opts(-jid) supported 0]
        foreach s [$client search services] {
            if {[string equal -nocase [dict get $s jid] $jid]} {
                Answer $opts(-command) [expr {$NS in [dict get $s features]}]
                return
            }
        }
        set info [$client muc room_info -jid $jid]
        if {[dict get $info fetched]} {
            Answer $opts(-command) [expr {$NS in [dict get $info features]}]
            return
        }
        $client disco Describe -jid $jid \
            -command [list apply {{ns command info} {
                if {$command ne ""} {
                    {*}$command [expr {$ns in [dict get $info features]}]
                }
            }} $NS $opts(-command)] \
            -onerror $opts(-onerror)
    }

    method subscribe {args} {
        array set opts {-jid "" -nick "" -password "" -events "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client mucsub subscribe $opts(-command) $opts(-onerror)]
        set room [RoomJid $opts(-jid) subscribe]
        if {$opts(-nick) eq ""} { error "mucsub subscribe: -nick is required" }
        set events [Events $opts(-events) subscribe]
        if {[$self Deferred $room $args]} return
        if {[$self CaptchaHeld $room]} {
            if {$opts(-onerror) ne ""} { {*}$opts(-onerror) $CAPTCHA_TEXT }
            return
        }
        set attrs [list -nick $opts(-nick)]
        if {$opts(-password) ne ""} { lappend attrs -password $opts(-password) }
        incr Subscribing($room)
        set token [incr SubSeq]
        lappend SubWaiting($room) $token $opts(-onerror)
        $client iq request -type set -to $room \
            -payload [Subscribe $attrs $events] \
            -command [mymethod OnSubscribed $room $opts(-nick) $events \
                $opts(-command) $opts(-onerror) $token]
    }

    typevariable CAPTCHA_TEXT "The room asks a CAPTCHA to subscribe"

    # A captcha-protected room challenged our subscribe (captcha.tcl, since
    # 1.2.15). It is not answered: ejabberd 26.09 lets a subscriber in
    # through its CAPTCHA by handing the subscribe's reply to the room as
    # its state, and the room process dies at its next stanza, every
    # occupant with it. The subscribes out
    # to it fail now with CAPTCHA_TEXT, and the room is not asked again for
    # CAPTCHA_HOLD_SECS (module state, across restarts): a host that
    # follows every room it joins at each connect would otherwise draw a
    # challenge, and a push of it, every few minutes.
    method ChallengedSubscribe {room} {
        set room [jid norm [jid bare $room]]
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] mucsub captcha:$room [tacky::clock seconds]]]}
        unset -nocomplain Subscribing($room)
        if {![info exists SubWaiting($room)]} return
        set waiting $SubWaiting($room)
        unset SubWaiting($room)
        foreach {token onerror} $waiting {
            set SubFailed($token) 1
            if {$onerror ne ""} { {*}$onerror $CAPTCHA_TEXT }
        }
    }

    # Whether $room challenged a subscribe of ours less than
    # CAPTCHA_HOLD_SECS ago.
    method CaptchaHeld {room} {
        if {[catch {[$client store] module_get_text [$client account_id] mucsub captcha:$room} at]
                || ![string is wide -strict $at]} { return 0 }
        expr {[tacky::clock seconds] - $at < $CAPTCHA_HOLD_SECS}
    }

    # Whether a subscribe of ours to $room is out and unanswered (captcha.tcl
    # takes the room's challenge to it as ours, never a stranger's).
    method IsSubscribing {room} {
        info exists Subscribing([jid norm [jid bare $room]])
    }

    # A subscribe to a room whose join is in flight waits for the join to
    # end (1: held). A captcha-protected ejabberd room challenges both and
    # keeps one held stanza per full JID, the last: a subscribe sent beside
    # the join displaced it, and whichever challenge was answered the room
    # took the subscription and dropped the join, which then never
    # completed ("can't join" on Android, where the app
    # follows every room it joins at each connect).
    method Deferred {room callArgs} {
        if {[catch {$client muc IsJoining $room} joining] || !$joining} { return 0 }
        jlog debug "mucsub: the subscribe to $room waits for our join to it"
        lappend Deferred($room) $callArgs
        return 1
    }

    method OnJoinEnded {event args} {
        set room [jid norm [jid bare [dict getdef $args -jid ""]]]
        if {$room eq ""} return
        if {![info exists Deferred($room)]} {
            # Joined under another nick than the subscription's (FollowNick).
            if {$event eq "<Joined>"} { $self FollowNick $room [dict getdef $args -nick ""] }
            return
        }
        if {![catch {$client muc IsJoining $room} joining] && $joining} return
        set calls $Deferred($room)
        unset Deferred($room)
        foreach callArgs $calls { $self subscribe {*}$callArgs }
    }

    method OnNickChanged {args} {
        if {![string is true -strict [dict getdef $args -self 0]]} return
        set room [dict getdef $args -jid ""]
        if {![jid valid $room]} return
        $self FollowNick [jid norm [jid bare $room]] [dict getdef $args -newNick ""]
    }

    # Our nick in a room we are subscribed to is $nick (a join, or a nick
    # change of ours, issue 74): a subscription under another nick is made
    # again under this one, its nodes kept. ejabberd keeps a subscription's
    # own nick, which a nick change in the room does not touch, and lists
    # the subscriber under it beside the occupant: one person twice in the
    # room's people, the old nick offline. A subscribe from a subscriber
    # with a new nick renames the subscription in place (mod_muc_room
    # process_iq_mucsub, set_subscriber); no unsubscribe first. Best
    # effort: a refusal is logged, the row stays as it was.
    # Not on a MUX service, nor where the service's rows name no nick (a MUX
    # one's of 0.3.1 and 0.4.0-beta1): our nick there is the room's, which
    # the subscription has no copy of, and a subscribe would be taken for our
    # choice of the level `all`, whatever the level was. The row alone takes
    # the nick. A row with no node (`none`) is never subscribed again: a
    # subscribe naming none asks for all.
    method FollowNick {room nick} {
        if {$nick eq ""} return
        $self Load
        if {![info exists Subs($room)] || [dict get $Subs($room) nick] eq $nick} return
        if {[dict get $Subs($room) nick] eq "" || [$client ask of keepsNick $room]} {
            $self Put $room $nick [dict get $Subs($room) events]
            return
        }
        if {[info exists Following($room)] && $Following($room) eq $nick} return
        set events [lmap e [dict get $Subs($room) events] {
            if {$e ni $NODES} continue
            set e
        }]
        if {![llength $events]} return
        jlog inform "mucsub: $room has us as '$nick'; our subscription follows from\
            '[dict get $Subs($room) nick]'"
        set Following($room) $nick
        $self subscribe -jid $room -nick $nick -events $events \
            -command [mymethod OnFollowed $room $nick] \
            -onerror [mymethod OnFollowed $room $nick]
    }

    method OnFollowed {room nick err} {
        if {[info exists Following($room)] && $Following($room) eq $nick} {
            unset Following($room)
        }
        if {$err ne ""} {
            jlog warn "mucsub: $room kept our subscription's nick, not '$nick': $err"
        }
    }

    # room -> the nick a FollowNick subscribe out to it asks for.
    variable Following -array {}

    method OnSubscribed {room nick asked command onerror token stanza} {
        if {[info exists SubFailed($token)]} {
            unset SubFailed($token)
            return
        }
        if {[info exists SubWaiting($room)]} {
            set i [lsearch -exact -integer [lmap {t e} $SubWaiting($room) { set t }] $token]
            if {$i >= 0} { set SubWaiting($room) [lreplace $SubWaiting($room) [expr {2 * $i}] [expr {2 * $i + 1}]] }
            if {![llength $SubWaiting($room)]} { unset SubWaiting($room) }
        }
        if {[info exists Subscribing($room)] && [incr Subscribing($room) -1] <= 0} {
            unset Subscribing($room)
        }
        if {[Failed $stanza $onerror "The room refused the subscription"]} return
        # The room answers with the nodes it took, which may be fewer than
        # were asked for; an answer that names none took them all.
        set events [NodeNames [xsearch $stanza subscribe -ns $NS -get node]]
        if {$events eq ""} { set events $asked }
        $self Put $room $nick $events
        $client emit mucsub <Subscribed> -jid $room -nick $nick -events $events
        $self ReadUnknown $room
        Answer $command ""
    }

    method unsubscribe {args} {
        array set opts {-jid "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client mucsub unsubscribe \
                $opts(-command) $opts(-onerror)]
        set room [RoomJid $opts(-jid) unsubscribe]
        $client iq request -type set -to $room \
            -payload [j unsubscribe -ns $NS] \
            -command [mymethod OnUnsubscribed $room $opts(-command) $opts(-onerror)]
    }

    method OnUnsubscribed {room command onerror stanza} {
        if {[Failed $stanza $onerror "The room refused to unsubscribe"]} return
        $self Gone $room requested
        Answer $command ""
    }

    # Every conference service of the domain is asked; their answers
    # replace the rows on those services (a room elsewhere, on another
    # domain's service, is not theirs to say). With no service known yet,
    # the stored rows.
    method subscriptions {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client mucsub subscriptions \
                $opts(-command) $opts(-onerror)]
        $self Reconcile [$client search services] $opts(-command) $opts(-onerror)
    }

    method OnServices {args} {
        $self Reconcile [dict get $args -services] "" ""
    }

    method Reconcile {services command onerror} {
        set asked {}
        foreach s $services {
            if {[IsMucSubService $s]} { lappend asked [jid norm [dict get $s jid]] }
        }
        if {$asked eq ""} {
            Answer $command [$self Rows]
            return
        }
        set id [incr GatherId]
        set Gather($id) [dict create waiting [llength $asked] answers {} failure ""]
        foreach service $asked {
            $client iq request -type get -to $service \
                -payload [j subscriptions -ns $NS] \
                -command [mymethod OnSubscriptions $id $service $command $onerror]
        }
    }

    # One reconcile's answers, gathered until every service has spoken.
    variable Gather -array {}
    variable GatherId 0

    method OnSubscriptions {id service command onerror stanza} {
        if {![info exists Gather($id)]} return
        if {[xsearch $stanza -get @type] eq "result"} {
            set rows {}
            foreach row [ParseRows [xsearch $stanza subscriptions -ns $NS -get node]] {
                set room [dict get $row jid]
                # A service speaks for its own rooms only.
                if {[jid resource $room] ne "" || [jid username $room] eq ""
                        || ![string equal -nocase [jid domain $room] $service]} continue
                lappend rows $row
            }
            dict lappend Gather($id) answers $service $rows
        } else {
            dict set Gather($id) failure $stanza
            jlog warn "mucsub: $service did not list our subscriptions:\
                [dict get [stanza_error $stanza] condition]"
        }
        dict incr Gather($id) waiting -1
        if {[dict get $Gather($id) waiting] > 0} return
        set done $Gather($id)
        unset Gather($id)
        if {[dict get $done answers] eq "" && $onerror ne ""} {
            Failed [dict get $done failure] $onerror "The service did not list the subscriptions"
            return
        }
        $self Replace [dict get $done answers]
        Answer $command [$self Rows]
    }

    # The rows on each answering service become its answer: a room it no
    # longer lists is unsubscribed (reason server), one it lists that we
    # did not have (another device subscribed) is subscribed, once something
    # else of the account speaks for it (Wanted).
    method Replace {answers} {
        $self Load
        foreach {service rows} $answers {
            set listed {}
            set refused {}
            foreach row $rows {
                set room [dict get $row jid]
                dict set listed $room 1
                set nick [dict get $row nick]
                set events [dict get $row events]
                set had [expr {[info exists Subs($room)] ? $Subs($room) : ""}]
                # A MUX service of before 0.4.0-beta2 names no nick.
                if {$nick eq "" && $had ne ""} { set nick [dict get $had nick] }
                if {$had ne "" && [dict get $had nick] eq $nick
                        && [dict get $had events] eq $events} continue
                set wanted [expr {$had ne "" || [$self Wanted $room]}]
                if {!$wanted || [info exists Unasked($room)]} {
                    set asked [expr {[info exists Unasked($room)] && [dict get $Unasked($room) asked]}]
                    set Unasked($room) [dict create nick $nick events $events asked $asked]
                    if {$wanted} { $self Take $room } elseif {$asked} { lappend refused $room } else { $self JudgeSoon }
                    continue
                }
                $self Put $room $nick $events
                if {$had eq ""} {
                    $client emit mucsub <Subscribed> -jid $room -nick $nick -events $events
                }
            }
            foreach room [array names Subs] {
                if {[string equal -nocase [jid domain $room] $service]
                        && ![dict exists $listed $room]} {
                    $self Gone $room server
                }
            }
            foreach room [array names Unasked] {
                if {![dict exists $listed $room] && [string equal -nocase [jid domain $room] $service]} {
                    $self Unheld $room
                    unset Unasked($room)
                }
            }
            if {[$client has message]} { $client message DropUnlisted $service [dict keys [dict remove $listed {*}$refused]] }
        }
    }

    # Whether anything but a service's list says that $room is a room of
    # ours: we are in it, joining or subscribing to it, or have it bookmarked;
    # its lines are here; it is a MUX service's, whose subscriptions come of
    # our membership, or of a gateway we are registered with. And whoever
    # lets strangers in has them all.
    method Wanted {room} {
        if {![$client has message] || [info exists Subscribing($room)]
                || [$client message strangers door messages_from_strangers]
                || [$client message IsKnownRoom $room] || [$client message messagestore roomSpoke $room?join]
                || [$client ask of keepsNick $room] || [$self IsKnownMux $room]
                || [$client ask of mayBeOurs $room]} { return 1 }
        expr {![catch {$client roster transportUser $room} gateway] && $gateway}
    }

    method OnMaybeWanted {args} {
        foreach room [array names Unasked] {
            if {![catch {$self Wanted $room} yes] && $yes} { $self Take $room }
        }
    }

    method JudgeSoon {} {
        if {$UnaskedTimer eq ""} { set UnaskedTimer [tacky::clock after $UNASKED_WAIT_MS [mymethod Judge]] }
    }

    # Nothing has spoken for them: the user is asked, as by an invitation of
    # the room's, once. Another device of ours may have subscribed with no
    # word of it anywhere, so none is ended, nor passed over in silence.
    method Judge {} {
        set UnaskedTimer ""
        $self OnMaybeWanted
        foreach room [array names Unasked] {
            if {[dict get $Unasked($room) asked]} continue
            dict set Unasked($room) asked 1
            $self Unheld $room
            if {[$client has message]} { $client message unlisted drop [jid domain $room] [$self ListedOn [jid domain $room]] }
            if {[$client muc RequestPending $room]
                    || [[$client store] module_get_text [$client account_id] mucsub no:$room] ne ""} continue
            jlog inform "mucsub: we are subscribed to $room and nothing here says that we asked to be: told as an invitation"
            set invite [j message -from $room -to [$client bare] -id [new_wire_id] {
                j x -ns http://jabber.org/protocol/muc#user { j invite }
            }]
            $client muc OnInvite $invite [lindex [xsearch $invite x] 0] 1
        }
    }

    # The rooms of $service whose archived events may still be wanted.
    method ListedOn {service} {
        lmap room [concat [array names Subs] [lmap r [array names Unasked] {
            if {[dict get $Unasked($r) asked]} continue
            set r
        }]] {
            if {[jid domain $room] ne $service} continue
            set room
        }
    }

    method Take {room} {
        set row $Unasked($room)
        $self Put $room [dict get $row nick] [dict get $row events]
        $client emit mucsub <Subscribed> -jid $room -nick [dict get $row nick] -events [dict get $row events]
        $self ReadUnknown $room
    }

    # What was held of the room is let go of.
    method Unheld {room} {
        if {![info exists Unknown($room)]} return
        set n [llength [dict get $Unknown($room) held]]
        unset Unknown($room)
        if {$n} { $client message HeldOver $n 1 }
    }

    # muc/invites.tcl: the user turned the room's invitation down.
    method Declined {room} {
        if {[$self subscribed -jid $room]} return
        [$client store] commit [list [::tacky::core::storage::op_module_put_text [$client account_id] mucsub no:$room 1]]
        if {[info exists Unasked($room)]} {
            $client iq request -type set -to $room -payload [j unsubscribe -ns $NS] \
                -command [mymethod OnGoneUnsubscribed $room]
        }
    }

    # A room's subscribers, which its admins may read.
    method subscribers {args} {
        array set opts {-jid "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client mucsub subscribers \
                $opts(-command) $opts(-onerror)]
        set room [RoomJid $opts(-jid) subscribers]
        $client iq request -type get -to $room \
            -payload [j subscriptions -ns $NS] \
            -command [mymethod OnSubscribers $opts(-command) $opts(-onerror)]
    }

    method OnSubscribers {command onerror stanza} {
        if {[Failed $stanza $onerror "The room did not list its subscribers"]} return
        Answer $command [ParseRows [xsearch $stanza subscriptions -ns $NS -get node]]
    }

    # An admin's forms: another user subscribed, or unsubscribed, by the
    # room's moderator.
    method subscribe_user {args} {
        array set opts {-jid "" -user_jid "" -nick "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client mucsub subscribe_user \
                $opts(-command) $opts(-onerror)]
        set room [RoomJid $opts(-jid) subscribe_user]
        set user [UserJid $opts(-user_jid) subscribe_user]
        if {$opts(-nick) eq ""} { error "mucsub subscribe_user: -nick is required" }
        $client iq request -type set -to $room \
            -payload [Subscribe [list -jid $user -nick $opts(-nick)] $DEFAULT_EVENTS] \
            -command [mymethod OnAdmin $opts(-command) $opts(-onerror)]
    }

    method unsubscribe_user {args} {
        array set opts {-jid "" -user_jid "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client mucsub unsubscribe_user \
                $opts(-command) $opts(-onerror)]
        set room [RoomJid $opts(-jid) unsubscribe_user]
        set user [UserJid $opts(-user_jid) unsubscribe_user]
        $client iq request -type set -to $room \
            -payload [j unsubscribe -ns $NS -jid $user] \
            -command [mymethod OnAdmin $opts(-command) $opts(-onerror)]
    }

    method OnAdmin {command onerror stanza} {
        if {[Failed $stanza $onerror "The room refused"]} return
        Answer $command ""
    }

    # Whether $room is among our subscriptions. The message and muc modules
    # ask it as `mucsub subscribed -jid $room`; a lone room JID is taken too.
    tackymethod subscribed {args} {
        if {[llength $args] == 1} {
            set room [lindex $args 0]
        } else {
            set room [dict get $args -jid]
        }
        if {![jid valid $room]} { return 0 }
        $self Load
        info exists Subs([jid norm [jid bare $room]])
    }

    # The nick we subscribed to the room with, "" when we are not.
    tackymethod nick {args} {
        set room [dict get $args -jid]
        if {![jid valid $room]} { return "" }
        $self Load
        set room [jid norm [jid bare $room]]
        if {![info exists Subs($room)]} { return "" }
        dict get $Subs($room) nick
    }

    # The rooms we are subscribed to, their bare JIDs sorted.
    tackymethod rooms {args} {
        $self Load
        lsort [array names Subs]
    }

    # muc.tcl: the room is gone for us (destroyed, or we were kicked or
    # banned), so is the subscription. A kicked or banned user's
    # subscription outlives the kick on ejabberd (the next <subscriptions/>
    # lists the room with every node, and the reconcile would bring it
    # back), so the room is told as `unsubscribe` tells it; a destroyed room
    # has nothing left to tell. Best effort: a refusal is logged, the row
    # stays dropped.
    method OnRoomGone {room reason} {
        if {![jid valid $room]} return
        set room [jid norm [jid bare $room]]
        if {![$self Gone $room $reason] || $reason ni {kicked banned}} return
        $client iq request -type set -to $room \
            -payload [j unsubscribe -ns $NS] \
            -command [mymethod OnGoneUnsubscribed $room]
    }

    method OnGoneUnsubscribed {room stanza} {
        if {[xsearch $stanza -get @type] eq "result"} return
        jlog warn "mucsub: $room refused to end our subscription after the kick:\
            [dict get [stanza_error $stanza] condition]"
    }

    # 1 when there was a row to drop.
    method Gone {room reason} {
        if {![$self Drop $room]} { return 0 }
        $client emit mucsub <Unsubscribed> -jid $room -reason $reason
        return 1
    }

    # -- incoming -----------------------------------------------------------

    # Claims a message that carries a MUC/Sub event (a pubsub#event whose
    # items are on a urn:xmpp:mucsub:nodes: node) or the room's word that
    # we are unsubscribed; anything else, a real PEP event among it, is
    # left to the rest of the chain. What is claimed is believed only from
    # the bare JID of a room we are subscribed to.
    method OnMessage {stanza} {
        if {[xsearch $stanza -get @type] ni {"" normal}} { return 0 }
        set items {}
        set unsubscribed 0
        foreach child [dict get $stanza children] {
            set tag [dict get $child tag]
            set ns [dict get $child ns]
            if {$tag eq "unsubscribe" && $ns eq $NS} {
                set unsubscribed 1
            } elseif {$tag eq "event" && $ns eq $NS_EVENT} {
                foreach sub [dict get $child children] {
                    if {[dict get $sub tag] ne "items"} continue
                    set node [if {[dict exists $sub attrs node]} {dict get $sub attrs node}]
                    if {[string first $NODE_PREFIX $node] == 0} { lappend items $sub }
                }
            }
        }
        if {$items eq "" && !$unsubscribed} { return 0 }

        set from [xsearch $stanza -get @from]
        set room ""
        if {[jid valid $from] && [jid resource $from] eq ""} {
            set room [jid norm $from]
        }
        if {$room eq "" || ![$self subscribed -jid $room]} {
            # A room we are subscribing to: its subscribers node tells of
            # our own subscription ahead of the IQ's result.
            if {$room ne "" && [info exists Subscribing($room)] && !$unsubscribed} {
                set items [lmap it $items {
                    if {[dict get $it attrs node] ne "${NODE_PREFIX}subscribers"} continue
                    set it
                }]
                if {$items eq ""} {
                    jlog debug "mucsub: event from '$from' before its subscribe result: dropped"
                    return 1
                }
            } elseif {$room ne "" && [info exists Unasked($room)]} {
                if {$unsubscribed} {
                    $self Unheld $room
                    unset Unasked($room)
                } elseif {![dict get $Unasked($room) asked]} {
                    $self HoldUnknown $room $stanza
                }
                return 1
            } elseif {$room ne "" && !$unsubscribed && [$self OnUnknown $room $stanza]} {
                return 1
            } else {
                jlog warn "mucsub: event from '$from', no room we are subscribed to: dropped"
                return 1
            }
        }
        if {$unsubscribed} {
            $self Gone $room removed
            return 1
        }
        # One the call tier sealed under the lock came when it was sealed, not
        # as the unlock reads it: the stamp stands on the wrapper, first of
        # its delays (callinbox::stamped).
        set came ""
        if {[$client replaying]} {
            set came [lindex [xsearch $stanza delay -ns urn:xmpp:delay -gather @stamp] 0]
        }
        foreach it $items {
            set name [string range [dict get $it attrs node] [string length $NODE_PREFIX] end]
            foreach item [dict get $it children] {
                if {[dict get $item tag] ne "item"} continue
                foreach inner [dict get $item children] {
                    if {$came ne ""} { dict set inner room_stamp $came }
                    $self OnEvent $room $name $inner
                }
            }
        }
        return 1
    }

    # An event from a room our rows do not list may be a subscription this
    # device has not heard of: another device of the account subscribed
    # after this one's last connect read them (OnServices), and each of its
    # events was dropped until the next connect -- hours on a PC whose
    # stream resumes; the phone had the room's messages, the PC none (r14,
    # the report of 2026-11-18). A room of one of our domain's MUC/Sub
    # services has its events held while that service is asked for our
    # subscriptions (Replace), and read once it lists the room; any other
    # sender's are dropped as before. 1 when the stanza was taken.
    method OnUnknown {room stanza} {
        set service [jid domain $room]
        if {[jid username $room] eq ""
                || (![$self IsOurService $service] && ![$self IsKnownMux $room])} { return 0 }
        if {[info exists Unknown($room)] && ![dict get $Unknown($room) asking]
                && [tacky::clock seconds] - [dict get $Unknown($room) at] < $UNKNOWN_ASK_SECS} { return 0 }
        if {![info exists Unknown($room)]} { set Unknown($room) $NothingHeld }
        if {![dict get $Unknown($room) asking]} {
            jlog inform "mucsub: an event from $room, which our subscriptions do not list; asking $service"
            dict set Unknown($room) asking 1
            dict set Unknown($room) at [tacky::clock seconds]
            $client iq request -type get -to $service -payload [j subscriptions -ns $NS] \
                -command [mymethod OnUnknownListed $room $service]
        }
        $self HoldUnknown $room $stanza
        return 1
    }

    typevariable NothingHeld {at 0 asking 0 held {} over 0}

    method HoldUnknown {room stanza} {
        if {![info exists Unknown($room)]} { set Unknown($room) $NothingHeld }
        set u $Unknown($room)
        set held 0
        if {[llength [dict get $u held]] < $UNKNOWN_HELD_MAX} {
            dict lappend u held $stanza
            set held 1
        } else {
            # Past the cap the event is lost: said once when it starts, and
            # counted for the service's answer.
            if {![dict getdef $u over 0]} {
                jlog warn "mucsub: $UNKNOWN_HELD_MAX events of $room held while [jid domain $room] is asked; later ones are dropped"
            }
            dict set u over [expr {[dict getdef $u over 0] + 1}]
        }
        set Unknown($room) $u
        # (It raises when the store fails, and the event comes again.)
        if {$held} { $client message HeldCopy }
    }

    # message.tcl HoldUnlisted: our archive has an event of $room, which our
    # rows do not list. 1 when the room may be one of ours: a MUX channel we
    # know or by its address one of a room we are in, or a room of a MUC/Sub
    # service of our domain's. That service is asked for our subscriptions,
    # by OnUnknown's measure.
    method Ask {room} {
        set service [jid domain $room]
        if {![$self IsOurService $service] && ![$self IsKnownMux $room]
                && ![$client ask of mayBeOurs $room]} { return 0 }
        set u [if {[info exists Unknown($room)]} {set Unknown($room)} else {string cat $NothingHeld}]
        set now [tacky::clock seconds]
        if {![dict get $u asking] && $now - [dict get $u at] >= $UNKNOWN_ASK_SECS} {
            # One question a service: its answer lists every room.
            foreach other [array names Unknown] {
                if {[jid domain $other] eq $service && [dict get $Unknown($other) asking]} { return 1 }
            }
            set Unknown($room) [dict replace $u asking 1 at $now]
            $client iq request -type get -to $service -payload [j subscriptions -ns $NS] \
                -command [mymethod OnUnknownListed $room $service]
        }
        return 1
    }

    # A MUX room or channel we know (mux.tcl ChannelOf), on any server:
    # its service answers MUC/Sub's subscriptions for the native join's
    # subscription, which no connect's walk of our own services learns
    # when the service is another server's (since 1.3.0-rc7).
    method IsKnownMux {room} {
        $client ask of roomSeen $room
    }

    method IsOurService {service} {
        if {[catch {$client search services} services]} { return 0 }
        foreach s $services {
            if {[IsMucSubService $s] && [string equal -nocase [dict get $s jid] $service]} { return 1 }
        }
        return 0
    }

    # The service's subscriptions: they replace our rows on it, as a
    # connect's do, and the held events are read if the room is among them.
    method OnUnknownListed {room service stanza} {
        if {![info exists Unknown($room)]} return
        set held [dict get $Unknown($room) held]
        set over [dict getdef $Unknown($room) over 0]
        dict set Unknown($room) asking 0
        dict set Unknown($room) held {}
        dict set Unknown($room) over 0
        if {$over} {
            jlog warn "mucsub: $over event(s) of $room past the $UNKNOWN_HELD_MAX held were dropped while $service was asked"
        }
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog warn "mucsub: $service did not list our subscriptions:\
                [dict get [stanza_error $stanza] condition]; [llength $held] event(s) of $room left to the archive"
            $client message HeldOver [llength $held] 0
            return
        }
        set rows {}
        foreach row [ParseRows [xsearch $stanza subscriptions -ns $NS -get node]] {
            set r [dict get $row jid]
            if {[jid resource $r] ne "" || [jid username $r] eq ""
                    || ![string equal -nocase [jid domain $r] $service]} continue
            lappend rows $row
        }
        if {[catch {$self Replace [list [jid norm $service] $rows]} err opts]} {
            $client message HeldOver [llength $held] 0
            return -options $opts $err
        }
        if {[info exists Unasked($room)] && ![dict get $Unasked($room) asked]} {
            # Not known yet whether we asked for it (Judge).
            dict set Unknown($room) held $held
            return
        }
        if {![$self subscribed -jid $room]} {
            $client message HeldOver [llength $held] 1
            jlog warn "mucsub: $service does not list $room among our subscriptions, or it is not of our asking;\
                [llength $held] event(s) of it dropped"
            return
        }
        if {$over} { $client message HeldOver 0 0 }
        dict set Unknown($room) held $held
        $self ReadUnknown $room
    }

    # What was held of a room that is ours after all.
    method ReadUnknown {room} {
        if {![info exists Unknown($room)]} return
        set held [dict get $Unknown($room) held]
        unset Unknown($room)
        foreach st $held {
            if {[catch {$client message ReadHeld [mymethod OnMessage $st]} err]} {
                jlog warn "mucsub: a held event of $room: $err"
            }
        }
    }

    method OnEvent {room name inner} {
        if {$name eq "subscribers"} {
            $self OnSubscriberEvent $room $inner
            return
        }
        if {$name eq "system"} {
            # Since 1.3.0-rc4, a MUX room's membership event
            # (muc/membership.tcl OwnEvent): the room's message from one of
            # its occupant JIDs, read as its messages are; OwnEvent takes it
            # only in a room known as MUX.
            set from [xsearch $inner -get @from]
            if {[dict get $inner tag] eq "message" && [xsearch $inner -get @type] eq "groupchat"
                    && [jid valid $from] && [jid norm [jid bare $from]] eq $room
                    && [jid resource $from] ne ""
                    && [llength [xsearch $inner event -ns https://ns.another.im/mux/0]]} {
                $client message OnSubscribedRoomMessage $room $inner
                return
            }
            jlog inform "mucsub: $room says [dict get $inner tag]" -stanza $inner
            return
        }
        # The room's stanza, from the room or one of its occupants: the
        # wrapper is the room's word, and it says nothing of another room.
        set from [xsearch $inner -get @from]
        if {![jid valid $from] || [jid norm [jid bare $from]] ne $room} {
            jlog warn "mucsub: $room relayed a $name event from '$from': dropped"
            return
        }
        set tag [dict get $inner tag]
        # A room we think we are in sends us neither its messages nor its
        # subject this way (muc HeardAsSubscriber): it is asked whether it
        # still has us. Not its subscribers node, which tells every
        # subscriber, an occupant or not.
        if {$name in {messages subject}} { catch {$client muc HeardAsSubscriber $room} }
        switch -- $name {
            messages {
                if {$tag ne "message" || [xsearch $inner -get @type] ne "groupchat"} return
                $client message OnSubscribedRoomMessage $room $inner
            }
            subject {
                if {$tag ne "message"} return
                $client muc OnSubscribedSubject $room $inner
            }
            affiliations - presence - presences {
                $client muc OnSubscribedPresence $room $inner
            }
            config {
                $client muc OnSubscribedConfig $room $inner
            }
            default {
                jlog debug "mucsub: $room sent an event on node $name: ignored"
            }
        }
    }

    method OnSubscriberEvent {room inner} {
        set tag [dict get $inner tag]
        if {[dict get $inner ns] ne $NS || $tag ni {subscribe unsubscribe}} return
        set user [xsearch $inner -get @jid]
        set nick [xsearch $inner -get @nick]
        if {[jid valid $user]} {
            set user [jid norm [jid bare $user]]
        } elseif {$user ne "" || $nick eq ""} {
            return
        }
        set subscribed [expr {$tag eq "subscribe"}]
        $client emit mucsub <SubscriberChanged> -jid $room -user_jid $user \
            -nick $nick -subscribed $subscribed
        # The room's people (muc people) list subscribers who are not in it;
        # we are never one of them.
        if {$user eq "" || ![jid matches-bare $user [$client cget -jid]]} {
            catch {$client muc OnSubscriberChanged $room $user $nick $subscribed}
        }
        # A moderator took us off the room's list.
        if {!$subscribed && $user ne "" && [jid matches-bare $user [$client cget -jid]]} {
            $self Gone $room removed
        }
    }

    # -- helpers ------------------------------------------------------------

    proc Answer {command value} {
        if {$command ne ""} { {*}$command $value }
    }

    # 1 (and -onerror told, with the stanza's text) when $stanza is no
    # result.
    proc Failed {stanza onerror fallback} {
        if {$stanza ne "" && [xsearch $stanza -get @type] eq "result"} { return 0 }
        set text $fallback
        if {$stanza ne ""} {
            set err [stanza_error $stanza]
            if {[dict get $err text] ne ""} {
                set text [dict get $err text]
            } elseif {[dict get $err condition] ne "unknown"} {
                set text "$fallback ([dict get $err condition])"
            }
        }
        if {$onerror ne ""} { {*}$onerror $text }
        return 1
    }

    # A room's bare JID, normalised; with $bareRoom 0 a service's too.
    proc RoomJid {jid cmd {bareRoom 1}} {
        if {![jid valid $jid] || [jid resource $jid] ne ""
                || ($bareRoom && [jid username $jid] eq "")} {
            error "mucsub $cmd: -jid must be a room's bare JID, got \"$jid\""
        }
        jid norm $jid
    }

    proc UserJid {jid cmd} {
        if {![jid valid $jid] || [jid username $jid] eq ""} {
            error "mucsub $cmd: -user_jid must be a user's JID, got \"$jid\""
        }
        jid norm [jid bare $jid]
    }

    proc Events {events cmd} {
        if {[llength $events] == 0} { return [lsort $DEFAULT_EVENTS] }
        foreach e $events {
            if {$e ni $NODES} {
                error "mucsub $cmd: unknown event \"$e\", expected one of $NODES"
            }
        }
        lsort -unique $events
    }

    proc Subscribe {attrs events} {
        j subscribe -ns $NS {*}$attrs {
            foreach e $events { j event -node $NODE_PREFIX$e }
        }
    }

    # The node names (messages, subject, ...) of a node's <event/> children.
    proc NodeNames {node} {
        if {$node eq ""} { return {} }
        set out {}
        foreach n [xsearch $node event -gather @node] {
            if {[string first $NODE_PREFIX $n] == 0} {
                lappend out [string range $n [string length $NODE_PREFIX] end]
            }
        }
        lsort -unique $out
    }

    # <subscription jid nick><event node/>...</subscription> rows, the ones
    # with a usable JID, as {jid nick events}.
    proc ParseRows {node} {
        if {$node eq ""} { return {} }
        set out {}
        xsearch $node subscription -script row {
            # A semi-anonymous room names a subscriber by nick alone to
            # whoever may not see real JIDs: jid "".
            set j_ [xsearch $row -get @jid]
            set nick [xsearch $row -get @nick]
            if {[jid valid $j_]} {
                set j_ [jid norm [jid bare $j_]]
            } elseif {$j_ eq "" && $nick ne ""} {
                set j_ ""
            } else {
                continue
            }
            lappend out [dict create jid $j_ nick $nick events [NodeNames $row]]
        }
        return $out
    }

    # A conference service that speaks MUC/Sub, from the domain walk (the
    # one muc service serverinfo names, and any other alike).
    proc IsMucSubService {s} {
        if {$NS ni [dict get $s features]} { return 0 }
        foreach i [dict get $s identities] {
            if {[dict get $i category] eq "gateway"} { return 0 }
        }
        foreach i [dict get $s identities] {
            if {[dict get $i category] eq "conference"} { return 1 }
        }
        return 0
    }
}
