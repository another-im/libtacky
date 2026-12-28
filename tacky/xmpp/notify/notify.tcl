# tacky_notify - which arriving message deserves an alert.
#
# A chat being looked at (chats looking: shown, and the app active) never
# alerts: not at arrival, not when a held alert fires, not for a catch-up.
# Otherwise a message alerts only while it sits past chat_own_read, and the
# watermark moving is what cancels or dismisses it.
#
# A live alert waits out notify_delay_ms first, so a read from another
# device landing just after can still cancel it.
#
# On a fresh stream a chat's catch-up alerts only once the account's
# XEP-0490 node has answered (message ReadPointsPending, or after
# ReadPointsWaitMs): it is judged against the read points the node
# brought, so what another device of ours read while this one was away is
# not told as unread.
#
# Then a grace period, as Conversations keeps one: while the user is busy
# on another device of the account -- a message of theirs from it, or its
# displayed marker (message <Elsewhere>) -- nothing alerts here for
# notify_grace_ms (default two minutes, 0 for none), in any chat. It runs
# from when that device was busy, the stanza's trusted stamp (a carbon
# replayed from a resumed queue or the offline flush is from then, not
# now), so one older than the grace starts none. Using this device ends
# it: the app made active (<Active>), a chat shown (chats:<Shown>), a send
# from here (message:<SentHere>). What arrived in it is not announced then
# but is not counted as announced either: a later alert of the chat, or
# its catch-up, still tells of it while it is unread; the chat's unread
# count is untouched.
#
# Policy per chat is `muted` plus `mentions`, and a mention overrides the
# mute; a room nobody set a policy for here follows its bookmark's XEP-0492
# setting (ShouldNotify says the order). Rooms default to muted, which leaves a public room pinging on your
# nick alone. A mute may carry `until` (docs/protocol/mute-0.md): "" for no limit on an
# unmuted chat, `never` for a permanent mute, or epoch seconds after which
# the chat returns to its kind's default (DefaultPolicy: a room to muted
# with mentions through, a 1:1 chat to unmuted) -- applied on every read
# (Settle) and at the latest by a timer at the moment itself, which tells
# <Settings> with the policy that holds from then on (Arm, LapseFire, since
# 1.5.0; before, nothing told it). A chat that had no level of its own when
# it was muted has none after the mute either (chatsync NoneBefore), so a
# room follows its bookmark again. A room's timed mute may
# say where it goes back to instead (Back, since 1.0.5: `all`, `mentions`
# or `none`, the level the room had when `chats mute` muted it), so a room
# that alerted on every message does so again and a silenced one stays so. The policy is
# device-local here; the chatsync module mirrors it to the account's other
# devices through the sync store.
#
#   notify get -chat J                 -> {muted B mentions B quiet B until U}
#                                         (U "" | never | RFC 3339 on the wire;
#                                         ShouldNotify's precedence applied),
#                                         with source own|bookmark|default and
#                                         bookmark_newer B (since 1.5.0)
#   notify set -chat J ?-muted B? ?-mentions B? ?-quiet B? ?-until ""|never|<epoch>?
#   notify told -chat J -ids {ID ..} ?-shown words|name|nothing?
#                                      -> how many were new: the host showed
#                                         these messages itself (since 1.5-rc3)
#   notify confirms ?-value B?         -> the host says so of each <Sealed>,
#                                         for this process (installation.tcl)
#   notify forget -chat J              -> `get`'s answer: the chat's own level,
#                                         end and quiet setting gone, here and
#                                         on the account's devices (since 1.5.0)
#
# Quiet (since 1.3.0): a chat that is not muted may be quiet,
# every message still told of but with no sound: its <Notify> says -quiet
# 1, unless the message mentions us, which rings as ever. A mute ends it
# (a muted chat is never quiet); a room's timed mute over a quiet room
# goes back to quiet (Back `quiet`). Kept in the account's settings
# (notify_quiet) beside notify_until, synced over the mute list as
# quiet='1', and pushed by mod_apush marked silent (push.tcl apushQuiet).
#
# For the other modules (not the wire):
#   $client notify Policy J          -> `get`'s without source and bookmark_newer
#   $client notify Back J            -> "" | all | quiet | mentions | none
#   $client notify SetBack J B       ;# where a room's timed mute lapses to
#   $client notify Before J          -> "" | all | quiet | mentions | none
#   $client notify SetBefore J B     ;# where `chats unmute` puts a room, and
#                                    ;# where a 1:1 chat's mute ends (`quiet`
#                                    ;# or ""); a `notify set` that leaves no
#                                    ;# mute clears both
#   $client notify Choose J {muted B ?mentions B? ?quiet B? ?until U? ?back B?
#       ?before B? ?record B?}       ;# the user's choice, from here: `set`'s work
#   $client notify Apply J POLICY    ;# another device's entry
#   $client notify Hold J POLICY     ;# chatsync's mirror at start
#   $client notify Drop J            ;# the chat's level gone, told
#   $client notify Clear J           ;# the same, not told
#
#   notify <Notify>     -jid J -timestamp T -nick N -body S -unread C -mention B
#                       -silent B (1: the message asked to be quiet, hints-0.md)
#                       -quiet B (1: the chat is quiet and this is no mention)
#                       -spoiler B (1: a XEP-0382 spoiler; -body is its hint,
#                       else `Spoiler`, never its words; 0 of a secret
#                       chat's line, whose -body is `Secret message`)
#                       -edited B (1, since 1.4.0: no new message, one read
#                       already that a correction made unread again, or
#                       one unread that a correction names us in now;
#                       then -timestamp is that message's, -quiet is 1
#                       and -mention whether the correction names us
#                       where the message did not)
#                       -unreadable not_for_us|crypto (since 1.5.0: an OMEMO
#                       message this device cannot read, message.tcl
#                       CountsUnreadable; -body is tacky's own words. One
#                       such alert a chat until it is read: Unreadable) or
#                       key_changed (since 1.5.0: one refused because
#                       its sender's identity key changed, a warning, told
#                       as any message is)
#                       -file_kind picture|video|voice|audio|file and
#                       -file_duration MS (since 1.5.0: the message's first
#                       file; never of a secret chat's or a spoiler's)
#                       -app_id A (since 1.5: no message, a WebXDC app's
#                       notify for us, AppNote; -timestamp has no row. Since
#                       1.5-rc7 one missed is told after the catch-up)
#                       -told name (since 1.5-rc3: the host showed it without
#                       its words while the main tier was shut; -quiet is 1)
#   notify <MissedCall> -jid J -timestamp T -nick N -sid S -reason R -video B
#   notify <Settings>   -jid J -muted B -mentions B -quiet B -until U
#                       (what `get` answers from then on; once a change, and
#                       once when a mute ends by itself. chatsync has noted
#                       the change by then, so a row built on it is right)
#
# A message is told of once, whoever told: this client in this run or an
# earlier one, the call tier (<Sealed>), or the host itself from a push
# (`told`). It stays unread and counted. By the message, not by a mark a
# chat: an older one never told is told beside a newer that was. One told
# as naming nobody is told again when it names us after all (an encrypted
# room's, opened). An edit's alert, an unreadable message's and a missed
# call's go by their own rules.
#
# A missed call (calls.tcl's calls:<Missed>: the caller gave up, the ring
# ran out, or it was turned away busy) alerts by the chat's mute like a
# message, with no delay and no watermark: a call has no read state. A call
# we declined ourselves, or another device of ours took, is not missed. While
# the main tier is shut the call tier tells it (client.tcl CallMissed), also
# one older than a ring that its archive walk brings; not told here again.

tacky::type tacky_notify {
    option -client -readonly yes

    variable client
    # {chat_jid timestamp} -> after token for an alert not yet fired.
    variable Pending
    # chat_jid -> newest timestamp already alerted in this run.
    variable LastAlerted
    # The messages the user was told of, in this run or an earlier one, by the
    # host's own notices (`told`) or here: {chat, a line end, an id} -> {US
    # MENTION SID}, oldest first. The id is the archive's, the sender's, or
    # @STAMP for a row with none; MENTION 0 where it was told as naming
    # nobody of us; SID the archive id it had then, for a sender may use an
    # id of its own again. Kept in the store, a row each (module_state
    # notify_told), ToldMax of them; what the call tier told is in the
    # record that tier keeps (ToldSealed, lockedinbox.tcl `rung`).
    variable Told {}
    variable ToldRead 0
    # Told as such by the host, but without the words (`-shown name`): there
    # `named`, here a fourth element `name` in Told's row.
    variable ToldSealed {}
    variable SealedAt {}
    variable NamedSealed {}
    variable ToldSalt ""
    # Of Told, what is still to be written (ToldWrite).
    variable ToldNew {}
    variable ToldSoon 0
    typevariable ToldMax 2000
    typevariable ToldIdsMax 1000
    # How far back a catch-up's sweep looks for one never told.
    typevariable SweepMax 200

    # Alerts emitted for one chat in one catch-up; `unread` still carries
    # the true total.
    typevariable CatchupBurstMax 10
    typevariable DefaultDelayMs 500
    typevariable DefaultGraceMs 120000
    # [clock milliseconds] of the last live sign of another device of ours
    # at work, 0 for none since start.
    variable ElsewhereAt 0
    # While the stream's fetch of the account's XEP-0490 node is out
    # (message ReadPointsPending): the chats whose catch-up is done, held,
    # so a chat another device of ours read through is not told as unread
    # before its read point arrives. ejabberd answers
    # the archive walk before the PEP fetch made beside it (the owner's
    # report, 2026-12-08: 62 messages answered on the laptop, told on the
    # phone as 62 unread). Released at message:<ReadPointsIn>, or after
    # ReadPointsWaitMs whatever comes.
    variable HeldChats {}
    variable HeldToken ""
    variable Releasing 0
    typevariable ReadPointsWaitMs 10000

    # The chats <Settings> is still to tell of (chat JID -> 1): a mute's end
    # a read applied, a policy held since start (Hold). And the timer that
    # tells them, or waits for the next end.
    variable Untold {}
    variable LapseToken ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set Pending [dict create]
        set LastAlerted [dict create]
        $client bus subscribe $self message:<New> [mymethod OnNew]
        $client bus subscribe $self message:<OwnRead> [mymethod OnOwnRead]
        $client bus subscribe $self message:<UnreadAgain> [mymethod OnUnreadAgain]
        $client bus subscribe $self message:<Elsewhere> [mymethod OnElsewhere]
        $client bus subscribe $self message:<CatchupDone> [mymethod OnCatchupDone]
        $client bus subscribe $self message:<ReadPointsIn> [mymethod ReleaseHeld]
        $client bus subscribe $self calls:<Missed> [mymethod OnMissedCall]
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Active> [mymethod OnHere]
        $client bus subscribe $self chats:<Shown> [mymethod OnShown]
        $client bus subscribe $self message:<SentHere> [mymethod OnHere]
        $self Arm
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$self ToldWrite}
        dict for {key token} $Pending { catch {tacky::clock after cancel $token} }
        if {$HeldToken ne ""} { catch {tacky::clock after cancel $HeldToken} }
        if {$LapseToken ne ""} { catch {tacky::clock after cancel $LapseToken} }
    }

    # -- policy ---------------------------------------------------------

    # The policy that applies to the chat (Policy) and, since 1.5.0, where
    # it comes from: `source` own, bookmark (a room's XEP-0492 setting) or
    # default (the chat's kind), and `bookmark_newer`, whether the room's
    # bookmark says something else than when its own level was chosen
    # (chatsync bookmarkNewer).
    tackymethod get {args} {
        array set opts $args
        set chat $opts(-chat)
        set policy [$self Policy $chat]
        set own [$self HasPolicy $chat]
        dict set policy source [if {$own} {
            string cat own
        } elseif {[$self RoomSetting $chat] ne "unspecified"} {
            string cat bookmark
        } else {
            string cat default
        }]
        dict set policy bookmark_newer [expr {$own && [$client chatsync bookmarkNewer $chat]}]
        return $policy
    }

    # The policy that applies to the chat, by ShouldNotify's precedence:
    # what the chat list shows and every alert follows.
    method Policy {chat} {
        set policy [$self OwnPolicy $chat]
        if {![$self HasPolicy $chat]} {
            set policy [SettingPolicy $policy [$self RoomSetting $chat]]
        }
        dict set policy until [UntilWire [dict get $policy until]]
        return $policy
    }

    # $policy, or what a room's XEP-0492 level $setting says over it.
    proc SettingPolicy {policy setting} {
        switch -- $setting {
            always     { return {muted 0 mentions 1 quiet 0 until ""} }
            on-mention { return {muted 1 mentions 1 quiet 0 until ""} }
            never      { return {muted 1 mentions 0 quiet 0 until ""} }
        }
        return $policy
    }

    # The chats something was ever set for here (chat JID -> 1): `get` of
    # any other is `Unset`'s answer. For the chat list, which asks for
    # every chat at once (chatlist.tcl Facts).
    method SetChats {} {
        set out {}
        foreach chat [$self Store notifyChats] { dict set out $chat 1 }
        catch { foreach chat [$client chatsync policyChats] { dict set out $chat 1 } }
        foreach key {notify_until notify_quiet} {
            set all [$client setting get -key $key]
            if {$all eq "" || [catch {dict keys $all} chats]} continue
            foreach chat $chats { dict set out $chat 1 }
        }
        return $out
    }

    # What `get` says of a chat nothing was set for, $setting a room's
    # XEP-0492 level.
    method Unset {chat setting} {
        SettingPolicy [dict merge [DefaultPolicy $chat] {quiet 0 until ""}] $setting
    }

    # Our own policy for the chat, or its kind's default when none was set:
    # {muted B mentions B quiet B until U}, U "" | never | epoch seconds, the
    # expiry applied. A room's XEP-0492 setting plays no part.
    method OwnPolicy {chat} {
        if {[$self Due $chat]} {
            $self Settle $chat
            dict set Untold $chat 1
            $self Arm
        }
        set policy [$self Store notifyPolicy $chat]
        dict set policy quiet [expr {![dict get $policy muted] && [$self Quiet $chat]}]
        dict set policy until [$self Until $chat]
        return $policy
    }

    # Whether the chat's mute has an end that has passed.
    method Due {chat} {
        set until [$self Until $chat]
        expr {[string is entier -strict $until] && $until <= [tacky::clock seconds]}
    }

    # The chat's mute ended (Due): what it leaves, applied here and not
    # told. A chat that had no level of its own before it has none again
    # (chatsync NoneBefore), and chatsync forgets it ($now 1: ended by the
    # user this moment, 0: by itself). Else a 1:1 chat is unmuted, quiet
    # when it was; a room is muted with mentions through again, not "every
    # message", which is a policy nobody chose and which the push lists
    # (ownLevel) would say too, so every room message would reach the phone
    # -- unless the mute said where the room was before it (Back): a room on
    # every message, or on mentions only, goes back to that.
    #
    # A room's mute for good under the timed one stays, and with it what an
    # unmute goes back to: Back is that mute's own level, Before (or the
    # want of any level, NoneBefore `before`) what was under it. The answer
    # is the NoneBefore left: `before` then, else "".
    method Settle {chat {now 0}} {
        set room [string match {*\?join} $chat]
        set back [$self Back $chat]
        set before [$self Before $chat]
        set none [$self NoneBefore $chat]
        set under [UnderTimed $room $back $before $none]
        if {$none ne "" && !$under} {
            $self Clear $chat
            $client chatsync Gone $chat $now
            return ""
        }
        set policy [BackPolicy $chat [expr {$room ? $back : $before}]]
        if {!$under} { $self SetBefore $chat "" }
        $self SetBack $chat ""
        $self Store setNotifyPolicy $chat [dict get $policy muted] [dict get $policy mentions]
        $self SetQuiet $chat [dict getdef $policy quiet 0]
        $self SetUntil $chat ""
        return $none
    }

    # Whether a room's timed mute lies over a mute for good.
    proc UnderTimed {room back before none} {
        expr {$room && $back in {mentions none}
            && ($none eq "before" || ($before ne "" && $before ne $back))}
    }

    # The room's level that decides its alerts, with a timed mute counted as
    # what it goes back to (Settle): all, quiet, mentions or none. For mux
    # (AlertLevel), the subscription of a converted room.
    method Standing {chat} {
        set policy [$self Policy $chat]
        if {[dict get $policy until] in {"" never}} { return [LevelOf $policy] }
        set back [$self Back $chat]
        set none [$self NoneBefore $chat]
        if {$none ne "" && ![UnderTimed 1 $back [$self Before $chat] $none]} {
            return [LevelOf [$self Unset $chat [$self RoomSetting $chat]]]
        }
        return [LevelOf [BackPolicy $chat $back]]
    }

    # The next end of a mute: a timer at it, at most a day ahead (then
    # looked at again), or at once while an end is still to be told.
    method Arm {} {
        if {$LapseToken ne ""} { tacky::clock after cancel $LapseToken; set LapseToken "" }
        set ms ""
        if {[dict size $Untold]} {
            set ms 0
        } else {
            set now [tacky::clock seconds]
            foreach until [dict values [$self Untils]] {
                if {![string is entier -strict $until] || $until <= $now} continue
                set left [expr {min(($until - $now) * 1000, 86400000)}]
                if {$ms eq "" || $left < $ms} { set ms $left }
            }
        }
        if {$ms ne ""} { set LapseToken [tacky::clock after $ms [mymethod LapseFire]] }
    }

    method LapseFire {} {
        set LapseToken ""
        foreach chat [dict keys [$self Untils]] {
            if {![$self Due $chat]} continue
            if {[catch {$self Settle $chat} err]} {
                jlog warn "notify: a mute's end was not applied: $err"
                continue
            }
            dict set Untold $chat 1
        }
        set told [dict keys $Untold]
        set Untold {}
        foreach chat $told { $self Tell $chat }
        $self Arm
    }

    # <Settings>: the policy that holds, bookmark and all.
    method Tell {chat} {
        set policy [$self Policy $chat]
        dict unset Untold $chat
        $client emit notify <Settings> -jid $chat \
            -muted [dict get $policy muted] \
            -mentions [dict get $policy mentions] \
            -quiet [dict get $policy quiet] \
            -until [dict get $policy until]
    }

    # An end that has passed is applied first, so what is left out here is
    # kept from what holds now.
    tackymethod set {args} {
        array set opts $args
        set chat $opts(-chat)
        $self OwnPolicy $chat
        set change {}
        foreach key {muted mentions quiet} {
            if {[info exists opts(-$key)]} { dict set change $key [AsBool $opts(-$key)] }
        }
        if {[info exists opts(-until)]} {
            set until $opts(-until)
            if {$until ni {"" never} && ![string is entier -strict $until]} {
                set until [::tacky_chatsync::Rfc3339ToEpoch $until]
            }
            dict set change until $until
        }
        $self Choose $chat $change
    }

    # A level chosen here, by the user: what $change leaves out stays.
    # chatsync notes it, and puts it in the store, before it is told
    # (issue #148: the chat list built its row from the bookmark, whose
    # setting holds until chatsync knows of a policy). A mute whose end is
    # now or past ends the chat's mute at once: noted, put and told is what
    # that leaves (issue #151).
    method Choose {chat change} {
        set had [$self HasPolicy $chat]
        set policy [dict merge [$self Store notifyPolicy $chat] \
            [dict filter $change script {k v} { expr {$k in {muted mentions}} }]]
        set muted [dict get $policy muted]
        if {!$muted} {
            $self SetUntil $chat ""
        } elseif {[dict exists $change until]} {
            $self SetUntil $chat [dict get $change until]
        }
        # Quiet belongs to a chat that is not muted: a mute ends it.
        if {$muted} {
            $self SetQuiet $chat 0
        } elseif {[dict exists $change quiet]} {
            $self SetQuiet $chat [dict get $change quiet]
        }
        set until [$self Until $chat]
        set timed [string is entier -strict $until]
        # Where a timed mute goes back to belongs to that mute alone, and
        # where an unmute goes back to belongs to a mute.
        $self SetBack $chat [expr {$timed ? [dict getdef $change back [$self Back $chat]] : ""}]
        $self SetBefore $chat [expr {$until ne "" ? [dict getdef $change before [$self Before $chat]] : ""}]
        # The chat had no level of its own before this mute (`back`: nor
        # does it after it; `before`: under a mute for good).
        set none ""
        if {$until ne ""} {
            set none [expr {$had ? [$self NoneBefore $chat] : "back"}]
            if {$none eq "back" && !$timed} { set none before }
        }
        $self Store setNotifyPolicy $chat $muted [dict get $policy mentions]
        # A timed mute over a level of its own leaves that level's word of
        # the bookmark: it comes back when the mute ends.
        $client chatsync Note $chat $none [dict getdef $change record [expr {!$had || !$timed}]]
        if {[$self Due $chat]} {
            set none [$self Settle $chat 1]
            if {[$self HasPolicy $chat]} { $client chatsync Note $chat $none 0 }
        }
        if {[$self HasPolicy $chat]} { $client chatsync Put $chat }
        $self Tell $chat
    }

    # A policy chatsync holds, another device's entry: one whose end has
    # passed is what that left.
    method Apply {chat policy} {
        $self Hold $chat $policy
        if {[$self Due $chat]} { $self Settle $chat }
        $self Tell $chat
    }

    # A policy as it stands, told from the event loop, an end that has passed
    # applied first (LapseFire): chatsync's mirror at start, when chatsync is
    # still being made and answers nothing yet.
    method Hold {chat policy} {
        set muted [AsBool [dict get $policy muted]]
        set until [expr {$muted ? [dict get $policy until] : ""}]
        $self SetUntil $chat $until
        $self SetQuiet $chat [expr {!$muted && [AsBool [dict getdef $policy quiet 0]]}]
        $self SetBack $chat [expr {[string is entier -strict $until] ? [dict getdef $policy back ""] : ""}]
        $self SetBefore $chat [expr {$muted ? [dict getdef $policy before ""] : ""}]
        $self Store setNotifyPolicy $chat $muted [AsBool [dict get $policy mentions]]
        dict set Untold $chat 1
        $self Arm
    }

    # The chat's own level, end and quiet setting gone, on the account's
    # other devices too: a room follows its bookmark again. Nothing is told
    # when it had none.
    tackymethod forget {args} {
        set chat [dict get $args -chat]
        set had [$self HasPolicy $chat]
        set policy [$self Policy $chat]
        $self Clear $chat
        $client chatsync Gone $chat 1
        if {$had || [$self Policy $chat] ne $policy} { $self Tell $chat }
        return [$self get -chat $chat]
    }

    method Drop {chat} {
        $self Clear $chat
        $self Tell $chat
    }

    method Clear {chat} {
        $self SetUntil $chat ""
        $self SetQuiet $chat 0
        $self SetBack $chat ""
        $self SetBefore $chat ""
        $self Store dropNotifyPolicy $chat
        dict unset Untold $chat
    }

    # chatsync's word on the chat's mute: "" when the chat had a level of
    # its own before it (or that is not known), `back` when it had none,
    # `before` when it had none before the mute for good this one is or
    # runs over.
    method NoneBefore {chat} {
        if {[catch {$client chatsync NoneBefore $chat} none]} { return "" }
        return $none
    }

    # Whether the chat is quiet (the file header), in the account's
    # settings: notify_quiet, a dict of the quiet chats.
    method Quiet {chat} {
        set all [$client setting get -key notify_quiet]
        if {$all eq "" || [catch {dict size $all}]} { return 0 }
        return [dict exists $all $chat]
    }

    method SetQuiet {chat quiet} {
        set all [$client setting get -key notify_quiet]
        if {$all eq "" || [catch {dict size $all}]} { set all {} }
        if {!$quiet} {
            if {![dict exists $all $chat]} return
            dict unset all $chat
        } else {
            if {[dict exists $all $chat]} return
            dict set all $chat 1
        }
        $client setting set -key notify_quiet -value $all
    }

    # The mute's end, per chat, in the account's settings: "" | never | epoch.
    method Until {chat} { dict getdef [$self Untils] $chat "" }

    method Untils {} {
        set all [$client setting get -key notify_until]
        if {$all eq "" || [catch {dict size $all}]} { return {} }
        return $all
    }

    method SetUntil {chat until} {
        set all [$self Untils]
        if {[dict getdef $all $chat ""] eq $until} return
        if {$until eq ""} {
            dict unset all $chat
        } else {
            dict set all $chat $until
        }
        $client setting set -key notify_until -value $all
        $self Arm
    }

    # Where a room's timed mute lapses to: "" for the room's default (an
    # older device's mute, or one of a room that was silenced), `all` for
    # every message, `mentions` for mentions only, `none` for silenced (a
    # room muted outright for good, or by its XEP-0492 `never`, then muted
    # for a time comes back silenced, not louder); a 1:1 chat has none. In
    # the account's settings beside notify_until.
    method Back {chat} { $self LevelKept notify_back $chat }
    method SetBack {chat back} { $self KeepLevel notify_back $chat $back }

    # The level a room had before it was muted, for good or for a time, in
    # Back's words: where `chats unmute` puts it (chatsync Unmute, since
    # 1.5.0). It is not Back when a room muted for good is muted for a time:
    # the lapse goes back to the mute for good, the unmute to what was before
    # both. "" when no level is known (a mute from before 1.5.0, or an older
    # device's). A 1:1 chat's is `quiet` or "": a quiet chat is quiet
    # again when its mute ends, by itself or not. In the account's settings
    # (notify_before).
    method Before {chat} { $self LevelKept notify_before $chat }
    method SetBefore {chat level} { $self KeepLevel notify_before $chat $level }

    method LevelKept {key chat} {
        set all [$client setting get -key $key]
        if {$all eq "" || [catch {dict size $all}]} { return "" }
        return [dict getdef $all $chat ""]
    }

    method KeepLevel {key chat level} {
        if {$level ni {all quiet mentions none} || (![string match {*\?join} $chat]
                && ($key ne "notify_before" || $level ne "quiet"))} { set level "" }
        set all [$client setting get -key $key]
        if {$all eq "" || [catch {dict size $all}]} { set all {} }
        if {$level eq ""} {
            if {![dict exists $all $chat]} return
            dict unset all $chat
        } else {
            if {[dict getdef $all $chat ""] eq $level} return
            dict set all $chat $level
        }
        $client setting set -key $key -value $all
    }

    # A room's policy ({muted M mentions N ?quiet Q?}) in Back's words.
    proc LevelOf {policy} {
        if {![dict get $policy muted]} {
            return [expr {[dict getdef $policy quiet 0] ? "quiet" : "all"}]
        }
        return [expr {[dict get $policy mentions] ? "mentions" : "none"}]
    }

    # The policy a lapsed mute leaves, or an unmute: the room's level before
    # it ($back), else the chat's kind's default.
    proc BackPolicy {chat back} {
        switch -- $back {
            all      { return {muted 0 mentions 1} }
            quiet    { return {muted 0 mentions 1 quiet 1} }
            mentions { return {muted 1 mentions 1} }
            none     { return {muted 1 mentions 0} }
        }
        return [DefaultPolicy $chat]
    }

    # The policy of a chat nobody set one for (messagestore notifyPolicy
    # says the same): a room muted with mentions through, a 1:1 chat
    # unmuted. Where a mute lapses and where `chats unmute` lands when no
    # earlier level of the room is known.
    proc DefaultPolicy {chat} {
        set room [string match {*\?join} $chat]
        return [dict create muted [expr {$room ? 1 : 0}] mentions 1]
    }

    proc UntilWire {until} {
        if {[string is entier -strict $until]} {
            return [clock format $until -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
        }
        return $until
    }

    # Precedence, first that speaks wins:
    #   1. a policy set for the chat (notify set, chats mute/unmute -- what
    #      chatsync mirrors to the account's devices): muted, a mention
    #      getting through when mentions is on;
    #   2. for a room, the bookmark's XEP-0492 setting as it applies to this
    #      client's identity (bookmarks get_notification): always alerts on
    #      every message, on-mention on mentions only, never not even then;
    #   3. the default of the chat's kind (messagestore notifyPolicy): a room
    #      muted with mentions on, a 1:1 chat unmuted.
    # So a choice made in this client stays the user's, and one made in
    # another XEP-0492 client governs a room nobody here has set.
    # notify get applies it, so the chat list shows what the alerts do.
    method ShouldNotify {chatJid mention} {
        set policy [$self Policy $chatJid]
        if {$mention && [dict get $policy mentions]} { return 1 }
        return [expr {![dict get $policy muted]}]
    }

    # Our own policy (OwnPolicy) as one level for the whole chat, for the
    # apush mute lists (push.tcl): {level all|quiet|mentions|none until U}. Only
    # what this account set, synced over chatsync, or the default of the
    # chat's kind: a room's XEP-0492 setting is left to the client that
    # fetches its messages, never put in a server's push filter. A 1:1 chat
    # has no mention to let through, so its mute reads none whatever
    # mentions says.
    method ownLevel {chat} {
        set policy [$self OwnPolicy $chat]
        if {![dict get $policy muted]} {
            return [dict create level [expr {[dict get $policy quiet] ? "quiet" : "all"}] until ""]
        }
        set room [string match {*\?join} $chat]
        set level [expr {$room && [dict get $policy mentions] ? "mentions" : "none"}]
        return [dict create level $level until [dict get $policy until]]
    }

    # Whether an alert for the chat goes out quiet: the chat is quiet and
    # the message does not mention us.
    method QuietFor {chatJid mention} {
        if {$mention} { return 0 }
        return [dict get [$self Policy $chatJid] quiet]
    }

    method HasPolicy {chatJid} {
        expr {![catch {$client chatsync hasPolicy $chatJid} has] && $has}
    }

    # The XEP-0492 level for a room's chat JID (room@service?join), or
    # unspecified for anything else.
    method RoomSetting {chatJid} {
        if {![string match {*\?join} $chatJid]} { return unspecified }
        if {[catch {$client bookmarks get_notification -jid [jid noquery $chatJid]} level]} {
            return unspecified
        }
        return $level
    }

    # -- arrival --------------------------------------------------------

    method OnNew {args} {
        array set opts {-jid "" -message ""}
        array set opts $args
        if {$opts(-jid) eq "" || $opts(-message) eq ""} return
        if {[dict get $opts(-message) is_outgoing]} return
        # A logged call is history, not a message to alert about; the call
        # itself rang while it was live.
        if {[dict exists $opts(-message) content]
                && [dict get $opts(-message) content type] eq "call"} return
        # Nor is a notice tacky wrote into the chat (callrows.tcl),
        # nor a network's service message (docs/protocol/service-0.md §4:
        # "never unread, never notified").
        if {[dict exists $opts(-message) content]
                && [dict get $opts(-message) content type] in {omemo_session service muc_membership webxdc_info}} return
        # An OMEMO message this device cannot read, alone or a day's run of
        # them, alerts by its own rule (Unreadable); one refused because its
        # sender's key changed is a warning, and alerts as a message does.
        if {[dict getdef $opts(-message) unreadable ""] ni {"" key_changed}} return
        set ts [dict get $opts(-message) timestamp]
        if {$ts < [$self Floor]} return
        if {$ts <= [$self Watermark $opts(-jid)]} return
        if {[$client chats looking -jid $opts(-jid)]} return
        # One from the past, the read points of our other devices still on
        # their way: judged with its chat once they are here (ReleaseHeld).
        if {[$self ReadPointsPending] && ![catch {$client message NewIsArchived} late] && $late} {
            dict set HeldChats $opts(-jid) 1
            $self ArmHeld
            return
        }
        set alert [$self LiveAlert $opts(-jid) $opts(-message)]
        if {$alert ne ""} { $self Schedule $alert }
    }

    # A live OMEMO message $msg of a 1:1 chat that this device cannot read
    # for $reason, just stored (message.tcl OnUnreadable): one alert a chat
    # until it is read, so a sender who does not encrypt for this device
    # gives one notice, not one a message. By the message's own stamp: the
    # row that shows it, a day's run, may stand past it and moves.
    variable UnreadableTold {}
    method Unreadable {chatJid msg reason} {
        set live [$self Store liveUnreadable $chatJid]
        if {$live eq "" || [lindex $live 0] < [$self Floor]} return
        if {![$self UnreadableNews $chatJid]} return
        if {[$client chats looking -jid $chatJid] || ![$self ShouldNotify $chatJid 0]} return
        $self Schedule [dict create jid $chatJid ts [lindex $live 1] mention 0 \
            from [dict get $msg from_jid] body [dict get $msg body] spoiler 0 \
            silent [string is true -strict [dict getdef $msg silent 0]] \
            quiet [$self QuietFor $chatJid 0] unreadable $reason \
            id [dict getdef $msg origin_id ""] server_id [dict getdef $msg server_id ""]]
    }

    # A WebXDC app's update that came as a stanza says something to us
    # (webxdc.tcl NoteFor): alerts by the chat's policy as a message from
    # -from would, as a mention when it names us and not everybody. -late 1:
    # from the archive, held as such a message is (OnNew).
    #
    # It is no row and never unread, so the store keeps that it is still to
    # be told: until it is, or the chat's policy, a read past it or the chat
    # looked at says it is not to be (AppDone). What the grace period holds
    # back, and what this process did not live to tell, waits for the next
    # catch-up, which tells it with the chat's messages (OnCatchupDone).
    method AppNote {args} {
        set jid [dict get $args -jid]
        if {[dict get $args -late] && [$self ReadPointsPending]} {
            dict set HeldChats $jid 1
            $self ArmHeld
            return
        }
        set alert [$self AppAlert $args]
        if {$alert ne ""} { $self Schedule $alert }
    }

    # The alert of an app's word to us ($note, webxdc NotesPending's), or ""
    # for one not to be told, which is noted.
    method AppAlert {note} {
        array set opts $note
        set jid $opts(-jid)
        set ts $opts(-timestamp)
        set alert [dict create jid $jid ts $ts mention $opts(-mention) from $opts(-from) \
            spoiler 0 silent 0 app_id $opts(-app_id) app_serial $opts(-serial) \
            id $opts(-id) server_id $opts(-server_id)]
        if {$ts < [$self Floor] || $ts <= [$self Watermark $jid] || [$client chats looking -jid $jid]
                || ![$self ShouldNotify $jid $opts(-mention)]} {
            $self AppDone $alert
            return ""
        }
        lassign [NoticeWords [$self IsSecret $jid] 0 "" $opts(-body)] body
        dict set alert body $body
        dict set alert quiet [$self QuietFor $jid $opts(-mention)]
        return $alert
    }

    # The alerts of what apps said to us in the chat and nobody was told,
    # the newest first.
    method AppAlerts {chatJid} {
        if {![$client has webxdc]} { return {} }
        set out {}
        foreach note [$client webxdc NotesPending $chatJid] {
            set alert [$self AppAlert $note]
            if {$alert eq ""} continue
            if {[$self ToldBefore $alert]} { $self AppDone $alert; continue }
            lappend out $alert
        }
        return $out
    }

    # Tells them now: of updates opened after they came (message
    # ReadKeyWaits, SetSigner).
    method AppNotes {chatJid} {
        if {[$self ReadPointsPending]} {
            dict set HeldChats $chatJid 1
            $self ArmHeld
            return
        }
        foreach alert [lreverse [$self AppAlerts $chatJid]] { $self Notify $alert }
    }

    # The alert's app has said its word, or is not to; nothing for a
    # message's.
    method AppDone {alert} {
        if {![dict exists $alert app_serial]} return
        $client webxdc NoteDone [dict get $alert jid] [dict get $alert app_id] [dict get $alert app_serial]
    }

    # The chat is shown: what its apps said to us is seen there.
    method OnShown {args} {
        $self OnHere
        set jid [dict getdef $args -jid ""]
        if {$jid ne "" && [$client has webxdc]} { $client webxdc NoteDone $jid }
    }

    # Whether the chat has such a message unread and none was told since it
    # was last read.
    method UnreadableNews {chatJid} {
        set live [$self Store liveUnreadable $chatJid]
        set read [$self Watermark $chatJid]
        expr {$live ne "" && [lindex $live 0] > $read
            && [dict getdef $UnreadableTold $chatJid 0] <= $read}
    }

    # What a notification says of a line of a secret chat.
    typevariable SecretPreview "Secret message"

    # {BODY SPOILER} of a notice about a line of WORDS: the one place that
    # says what of a line may be told. Of a secret chat nothing its people
    # wrote, a spoiler's hint included; of a XEP-0382 spoiler its hint, else
    # `Spoiler`.
    proc NoticeWords {secret spoiler hint words} {
        if {$secret} { return [list $SecretPreview 0] }
        if {$spoiler} { return [list [SpoilerPreview $hint] 1] }
        list $words 0
    }

    # Whether the chat is a secret one, of which a notification tells no word
    # and no file. The message module says it, by the chat's rows too where
    # the module that wrote them is off; with no answer it is one.
    method IsSecret {chatJid} {
        expr {[catch {$client message PrivateChat $chatJid} private] || $private ne ""}
    }

    # The alert of the chat's message $msg as it is now, or "" when the
    # chat's policy tells none.
    method LiveAlert {chatJid msg} {
        set ts [dict get $msg timestamp]
        set mention [$self Store mentionAt $chatJid $ts]
        if {![$self ShouldNotify $chatJid $mention]} { return "" }
        set secret [$self IsSecret $chatJid]
        lassign [NoticeWords $secret [string is true -strict [dict getdef $msg spoiler 0]] \
            [dict getdef $msg spoiler_hint ""] [ContentPreview $msg]] body spoiler
        # A silent message (docs/protocol/hints-0.md) alerts quietly: the
        # host posts it with no sound, vibration or banner.
        set silent [expr {[string is true -strict [dict getdef $msg silent 0]]
            && [dict getdef $msg silent 0]}]
        # The message's ids, for a host that also shows pushes: mod_apush's
        # summary names the same two (`id`, `archive_id`), so the one
        # message is told of once.
        return [dict create key_changed [expr {[dict getdef $msg unreadable ""] eq "key_changed"}] \
            jid $chatJid ts $ts mention $mention \
            from [dict get $msg from_jid] body $body silent $silent spoiler $spoiler \
            quiet [$self QuietFor $chatJid $mention] file [if {!$secret} {FileOf $msg}] \
            id [dict getdef $msg origin_id ""] \
            server_id [dict getdef $msg server_id ""]]
    }

    method Schedule {alert} {
        set key [PendingKey $alert]
        if {[dict exists $Pending $key]} return
        set delay [$self Delay]
        if {$delay <= 0} {
            $self Fire $alert
            return
        }
        dict set Pending $key [tacky::clock after $delay [mymethod FireDelayed $alert]]
    }

    # A correction may have come meanwhile (OnUnreadAgain leaves it to this
    # alert): the message is told as it is now, if still by the policy.
    method FireDelayed {alert} {
        set jid [dict get $alert jid]
        set msg [lindex [$self Store get ids $jid [list [dict get $alert ts]]] 0]
        if {$msg ne "" && [dict getdef $msg edited 0] && ![dict getdef $msg retracted 0]} {
            dict unset Pending [PendingKey $alert]
            set alert [$self LiveAlert $jid $msg]
            if {$alert eq ""} return
        }
        $self Fire $alert
    }

    method Fire {alert} {
        dict unset Pending [PendingKey $alert]
        set chatJid [dict get $alert jid]
        if {[dict get $alert ts] <= [$self Watermark $chatJid]} { $self AppDone $alert; return }
        if {[dict exists $alert unreadable]} {
            # Read since, or readable by now, or told; the run may have moved.
            if {![$self UnreadableNews $chatJid]} return
            dict set alert ts [lindex [$self Store liveUnreadable $chatJid] 1]
        }
        if {[$client chats looking -jid $chatJid]} { $self AppDone $alert; return }
        $self Notify $alert
    }

    # The node's answer is in (or never came in ReadPointsWaitMs): the
    # catch-ups held are judged now, against the read points it brought.
    # A live alert is not held: it waits out notify_delay_ms, and the
    # node's answer comes well within that.
    method ReleaseHeld {args} {
        if {$HeldToken ne ""} {
            catch {tacky::clock after cancel $HeldToken}
            set HeldToken ""
        }
        set chats [dict keys $HeldChats]
        set HeldChats {}
        set Releasing 1
        try {
            foreach chatJid $chats { $self OnCatchupDone -jid $chatJid }
        } finally {
            set Releasing 0
        }
    }

    method ArmHeld {} {
        if {$HeldToken ne ""} return
        set HeldToken [tacky::clock after $ReadPointsWaitMs [mymethod ReleaseHeld]]
    }

    method ReadPointsPending {} {
        if {$Releasing} { return 0 }
        expr {![catch {$client message ReadPointsPending} pending] && $pending}
    }

    # Forward-only per chat, so a catch-up sweep and a live arrival can't
    # announce the same message twice. One held back by the grace period
    # is not marked announced: a later alert or catch-up still tells of it.
    # An `edited` one (OnCatchupDone) is news of a message passed already.
    method Notify {alert} {
        set chatJid [dict get $alert jid]
        set ts [dict get $alert ts]
        set edited [dict getdef $alert edited 0]
        # (an app's word is no row, so it may have a message's stamp)
        set last [dict getdef $LastAlerted $chatJid 0]
        if {!$edited && $ts <= $last && !($ts == $last && [dict exists $alert app_serial])} return
        if {[$self InGrace]} return
        set unreadable [dict getdef $alert unreadable ""]
        set byMessage [expr {!$edited && $unreadable eq ""}]
        if {$byMessage && [$self ToldBefore $alert]} { $self AppDone $alert; return }
        set named [expr {$byMessage && [$self ToldNamed $alert]}]
        if {!$edited} { dict set LastAlerted $chatJid $ts }
        if {$unreadable ne ""} {
            dict set UnreadableTold $chatJid [lindex [$self Store liveUnreadable $chatJid] 0]
        }
        dict unset EditLeft [list $chatJid $ts]
        set nick [$self SenderName $chatJid [dict get $alert from]]
        # XEP-0245: a /me action reads "* <nick> <rest>", live or caught up.
        set body [dict get $alert body]
        if {[styling::is_me $body]} { set body [styling::me_text $body $nick] }
        $client emit notify <Notify> -jid $chatJid -timestamp $ts \
            -nick $nick \
            -body $body \
            -unread [$self Store unreadCount $chatJid] \
            -mention [dict get $alert mention] \
            -silent [dict getdef $alert silent 0] \
            -spoiler [dict getdef $alert spoiler 0] \
            -quiet [expr {$named || [dict getdef $alert quiet 0]}] \
            {*}[if {$named} {list -told name}] \
            {*}[if {$edited} {list -edited 1}] \
            {*}[if {$unreadable ne ""} {list -unreadable $unreadable}] \
            {*}[if {[dict getdef $alert key_changed 0]} {list -unreadable key_changed}] \
            {*}[dict getdef $alert file {}] \
            {*}[if {[dict exists $alert app_id]} {list -app_id [dict get $alert app_id]}] \
            -id [dict getdef $alert id ""] \
            -server_id [dict getdef $alert server_id ""]
        # The host first: a kill in between has it told twice, never not at all.
        if {$byMessage || $edited} { $self ToldAdd $alert }
        $self AppDone $alert
    }

    # -- what was told ----------------------------------------------------

    # told -chat J -ids {ID ..}: the host showed these messages itself (a push,
    # a service worker): none is told of again. An id is the archive's or the
    # sender's, as <Notify>, <Sealed> and the push name them; one of a message
    # not here yet is kept as well. How many were not known as told.
    #
    # -shown says how: `words` (the default), `name`, who wrote and not what,
    # whose words <Notify> still brings (-told name), or `nothing`, which
    # leaves it to be told of.
    tackymethod told {args} {
        lassign [ToldArgs $args] chat ids shown
        $self ToldLoad
        set chat [ToldChat $chat]
        set new 0
        foreach id $ids {
            if {$id eq "" || [string length $id] > 1024} continue
            if {$shown ne "words"} {
                if {$shown eq "nothing" || [$self ToldKnown $chat $id]} continue
                set value [list [tacky::clock microseconds] 1 "" name]
                dict set Told $chat\n$id $value
                dict set ToldNew $chat\n$id $value
                incr new
                continue
            }
            set known [$self ToldKnown $chat $id]
            $self ToldPut $chat\n$id 1 ""
            if {!$known} { incr new }
        }
        $self ToldWrite
        return $new
    }

    # The host's word for its process (installation.tcl keeps it).
    method confirms {args} { [$client cget -owner] notify confirms {*}$args }

    # `told`'s arguments, checked: {chat ids shown}.
    proc ToldArgs {given} {
        variable ToldIdsMax
        array set opts {-ids {} -shown words}
        array set opts $given
        if {[llength $opts(-ids)] > $ToldIdsMax} {
            return -code error -errorcode {TACKY NOTIFY ARGS} "notify told: more than $ToldIdsMax ids"
        }
        if {$opts(-shown) ni {words name nothing}} {
            return -code error -errorcode {TACKY NOTIFY ARGS} \
                "notify told: -shown is words, name or nothing, got \"$opts(-shown)\""
        }
        list $opts(-chat) $opts(-ids) $opts(-shown)
    }

    # Whether the host names by ID in CHAT a message known as told. A sender's
    # id told of longer ago (SameIdUs) is another message's by now: the entry
    # goes to its row's name, and the id is free.
    method ToldKnown {chat id} {
        set key $chat\n$id
        set now [tacky::clock microseconds]
        if {[dict exists $Told $key]} {
            lassign [dict get $Told $key] at _ was
            if {$was eq $id || $now - $at <= [SameIdUs]} { return 1 }
            $self ToldAside $key
        }
        $self ToldBySealed [dict create jid $chat ts $now id $id server_id $id mention 0]
    }

    # How long one id of a sender's is taken for one message where no row says
    # so: as long as the store takes it (messagestore IsDuplicate).
    proc SameIdUs {} {
        if {[info exists ::tacky_messagestore::SameIdUs]} { return $::tacky_messagestore::SameIdUs }
        return 43200000000
    }

    # A chat as every tier names it: a room by its bare JID.
    proc ToldChat {chat} {
        regsub {\?join$} $chat {} chat
        if {[catch {jid norm $chat} norm]} { return $chat }
        return $norm
    }

    method ToldLoad {} {
        if {$ToldRead} return
        set ToldRead 1
        set rows {}
        catch {
            foreach {key value} [[$client store] module_prefix [$client account_id] notify_told] {
                lappend rows [list $key [encoding convertfrom utf-8 $value]]
            }
        }
        foreach row [lsort -integer -index {1 0} $rows] { dict set Told {*}$row }
        catch {
            set cs [$client cget -call-store]
            if {$cs ne ""} {
                set jid [$client AccountKey]
                set kept [::tacky::callinbox::told $cs $jid]
                set ToldSealed [dict getdef $kept rung {}]
                set SealedAt [dict getdef $kept sent_at {}]
                set NamedSealed [dict getdef $kept named {}]
                set ToldSalt [dict getdef [::tacky::callinbox::hints $cs $jid] salt ""]
            }
        }
    }

    # The keys the call tier's record may have ALERT's message under: by the
    # archive's id; and by the sender's, which it may use again, where that was
    # told no longer than SameIdUs before this message's stamp and no other
    # message has met it since (Told).
    method SealedKeys {alert} {
        set chat [ToldChat [dict get $alert jid]]
        set id [dict getdef $alert id ""]
        set keys [list [::tacky::callinbox::told_key $ToldSalt $chat [dict getdef $alert server_id ""] ""]]
        set own [::tacky::callinbox::told_key $ToldSalt $chat "" $id]
        if {$own ne "" && [$self SealedIs $own $alert $id]} { lappend keys $own }
        return $keys
    }
    method SealedIs {key alert id} {
        if {![dict exists $ToldSealed $key] && ![dict exists $NamedSealed $key]} { return 0 }
        set at [dict getdef $SealedAt $key ""]
        set met [dict getdef $Told [ToldChat [dict get $alert jid]]\n$id {}]
        if {[llength $met] && ($at eq "" || [lindex $met 0] / 1000000 >= $at)} {
            return [$self ToldIs $met $alert $id]
        }
        if {$at eq ""} { return [$self ToldFirst $alert $id 0] }
        set at [expr {$at * 1000000}]
        expr {[dict get $alert ts] <= $at + [SameIdUs] && [$self ToldFirst $alert $id $at]}
    }

    method ToldBySealed {alert} {
        if {![dict size $ToldSealed]} { return 0 }
        foreach key [$self SealedKeys $alert] {
            if {$key ne "" && [dict exists $ToldSealed $key]
                    && ([dict get $ToldSealed $key] || ![dict get $alert mention])} { return 1 }
        }
        return 0
    }

    # Whether the message ALERT is of was told without its words, and names
    # us only where it was told so.
    method ToldNamed {alert} {
        $self ToldLoad
        set chat [ToldChat [dict get $alert jid]]
        foreach i [list [dict getdef $alert server_id ""] [dict getdef $alert id ""]] {
            set entry [dict getdef $Told $chat\n$i {}]
            if {$i ne "" && [lindex $entry 3] eq "name" && [$self ToldIs $entry $alert $i]} { return 1 }
        }
        if {![dict size $NamedSealed]} { return 0 }
        foreach key [$self SealedKeys $alert] {
            if {$key ne "" && [dict exists $NamedSealed $key]} {
                return [expr {[dict get $NamedSealed $key] || ![dict get $alert mention]}]
            }
        }
        return 0
    }

    # Whether ENTRY, kept under KEY (an archive's id, a sender's, `@` and a
    # row's stamp), is of the message ALERT is of. A sender may use its id
    # again, for another message: the row tells two apart, the store having
    # judged what is a copy (messagestore IsDuplicate), then the archive's ids
    # where both have one, and in a room the occupant's nick. What the host
    # named has no row yet: it is the first message under the id, of that time
    # by its own stamp, and is bound to it then (ToldBefore).
    method ToldIs {entry alert key} {
        lassign $entry at _ was _ row nick
        set sid [dict getdef $alert server_id ""]
        set ts [dict get $alert ts]
        if {$was ne "" && $was eq $sid} { return 1 }
        if {$nick ne "" && [ToldNick $alert] ni [list "" $nick]} { return 0 }
        if {$row eq $ts || $key eq "@$ts"} { return 1 }
        if {$was ne "" && $sid ne ""} { return 0 }
        if {$row eq ""} {
            return [expr {$key eq $sid || $ts <= $at + [SameIdUs] && [$self ToldFirst $alert $key $at]}]
        }
        set jid [dict get $alert jid]
        # (a row that moves takes its entry along: RowMoved)
        if {[$self Store rowAt $jid $ts] ne ""} { return 0 }
        expr {abs($ts - $row) <= [SameIdUs]}
    }

    # Whether no row before ALERT's has the sender's ID, of those that may have
    # been told AT: a sweep meets the newest first.
    method ToldFirst {alert id at} {
        set ts [dict get $alert ts]
        set from [expr {$at - [SameIdUs]}]
        foreach row [$self Store rowsByTarget [dict get $alert jid] $id] {
            set t [dict get $row timestamp]
            if {[dict getdef $row origin_id ""] eq $id && $t < $ts && $t >= $from} { return 0 }
        }
        return 1
    }

    # The stamp of ALERT's row, "" where it is `rowless`, a notice's (mentionnotice.tcl
    # TellMention): the row a join brings later may have another.
    proc ToldRow {alert} {
        if {[dict getdef $alert rowless 0]} { return "" }
        dict get $alert ts
    }

    # The nick of the occupant ALERT's message is from, "" in a chat of two and
    # where the alert does not say.
    proc ToldNick {alert} {
        if {[dict exists $alert nick]} { return [dict get $alert nick] }
        if {![string match {*\?join} [dict get $alert jid]]} { return "" }
        set from [dict getdef $alert from ""]
        if {![jid valid $from]} { return "" }
        jid resource $from
    }

    # Whether the message ALERT is of was told: as naming us, where it does.
    method ToldBefore {alert} {
        $self ToldLoad
        set chat [ToldChat [dict get $alert jid]]
        set sid [dict getdef $alert server_id ""]
        set id [dict getdef $alert id ""]
        set mention [string is true -strict [dict getdef $alert mention 0]]
        dict set alert mention $mention
        foreach key [list $sid $id @[dict get $alert ts]] {
            if {$key eq "" || ![dict exists $Told $chat\n$key]} continue
            set entry [dict get $Told $chat\n$key]
            if {[lindex $entry 3] eq "name"} continue
            if {![$self ToldIs $entry $alert $key]} continue
            # Met: it is this message's from here on.
            $self ToldPut $chat\n$key [lindex $entry 1] $sid [ToldRow $alert] [ToldNick $alert]
            $self ToldWriteSoon
            if {[lindex $entry 1] || !$mention} { return 1 }
        }
        if {![$self ToldBySealed $alert]} { return 0 }
        if {$id ne "" && $id ne $sid} {
            $self ToldTake $chat\n$id $alert
            $self ToldPut $chat\n$id $mention $sid [ToldRow $alert] [ToldNick $alert]
            $self ToldWriteSoon
        }
        return 1
    }

    method ToldAdd {alert} {
        $self ToldLoad
        set chat [ToldChat [dict get $alert jid]]
        set sid [dict getdef $alert server_id ""]
        set id [dict getdef $alert id ""]
        set mention [string is true -strict [dict getdef $alert mention 0]]
        set keys [lmap key [lsort -unique [list $sid $id]] { if {$key eq ""} continue; set key }]
        if {![llength $keys]} { set keys [list @[dict get $alert ts]] }
        foreach key $keys {
            $self ToldTake $chat\n$key $alert
            $self ToldPut $chat\n$key $mention $sid [ToldRow $alert] [ToldNick $alert]
        }
        $self ToldWriteSoon
    }

    # In the commit that files the messages, where one is open; else one for
    # all told in this turn.
    method ToldWriteSoon {} {
        if {![dict size $ToldNew]} return
        if {![catch {[$client store] holding} open] && $open} {
            $self ToldWrite
        } elseif {!$ToldSoon} {
            set ToldSoon 1
            tacky::clock after idle [list catch [mymethod ToldWrite]]
        }
    }

    # KEY's entry: when it was told, as a mention or not, the archive's id,
    # `name` where the host told who wrote and not what, the stamp ROW of its
    # message and the occupant's NICK. "" is not known, as of one the host
    # names, and leaves what was; with nothing new nothing is written.
    method ToldPut {key mention sid {row ""} {nick ""}} {
        lassign [dict getdef $Told $key {}] _ asMention wasSid how wasRow wasNick
        if {[dict exists $Told $key] && $how ne "name"} {
            if {$asMention eq "1"} { set mention 1 }
            if {$sid eq ""} { set sid $wasSid }
            if {$row eq ""} { set row $wasRow }
            if {$nick eq ""} { set nick $wasNick }
            if {$asMention eq $mention && $sid eq $wasSid && $row eq $wasRow} return
        }
        set value [list [tacky::clock microseconds] $mention $sid "" $row $nick]
        dict unset Told $key
        dict set Told $key $value
        dict set ToldNew $key $value
    }

    # KEY is to be ALERT's message's: another's under it is set aside.
    method ToldTake {key alert} {
        if {![dict exists $Told $key]} return
        set id [string range $key [string first \n $key]+1 end]
        if {![$self ToldIs [dict get $Told $key] $alert $id]} { $self ToldAside $key }
    }

    # The message told under KEY is known by its row alone from here on.
    method ToldAside {key} {
        set entry [dict get $Told $key]
        set row [lindex $entry 4]
        dict unset Told $key
        if {$row eq ""} return
        set aside [string range $key 0 [string first \n $key]]@$row
        dict set Told $aside $entry
        dict set ToldNew $aside $entry
    }

    # CHATJID's row at WAS is at TS now (message.tcl MoveRow).
    method RowMoved {chatJid was ts} {
        $self ToldLoad
        if {![dict size $Told]} return
        set chat [ToldChat $chatJid]
        set row [$self Store rowAt $chatJid $ts]
        foreach key [list [dict getdef $row server_id ""] [dict getdef $row origin_id ""] @$was] {
            set entry [dict getdef $Told $chat\n$key {}]
            if {$key eq "" || [lindex $entry 4] ne $was} continue
            lset entry 4 $ts
            if {$key eq "@$was"} { set key @$ts }
            dict set Told $chat\n$key $entry
            dict set ToldNew $chat\n$key $entry
        }
        $self ToldWriteSoon
    }

    method ToldWrite {} {
        set ToldSoon 0
        if {![dict size $ToldNew]} return
        set acc [$client account_id]
        set ops {}
        dict for {key value} $ToldNew {
            lappend ops [::tacky::core::storage::op_module_put_text $acc notify_told $key $value]
        }
        if {[dict size $Told] > $ToldMax} {
            foreach key [lrange [dict keys $Told] 0 end-[expr {$ToldMax * 3 / 4}]] {
                dict unset Told $key
                lappend ops [::tacky::core::storage::op_module_delete $acc notify_told $key]
            }
        }
        set ToldNew {}
        if {[catch {[$client store] submit $ops} err]} {
            jlog warn "notify: what was told was not kept, a restart may tell it again: $err"
        }
    }

    # A message read already is unread again: a peer's correction came late,
    # changed much of it or names us where it did not; or a message still
    # unread is corrected to name us (message.tcl UnreadAgain; -timestamp the
    # row's, -at the correction's time, -mention 1 for a correction that
    # names us now). One quiet alert a message and burst of corrections
    # (EditBurstUs since the last one told for it), by the chat's policy:
    # as a mention for one that names us now (a chat muted with mentions
    # through tells it, one silenced does not), else as any message (a
    # room on mentions only tells it not: the app's issue #287, an old
    # message edited there rang as a mention). Only for a correction that
    # comes now: one an archive brings from EditBurstUs ago or more is the
    # badge's alone. Not while the chat is looked at, nor in the grace of a
    # read elsewhere (InGrace). <Notify> says -edited 1 -quiet 1 and
    # -mention as the correction is, the row's stamp and its words as they
    # are now.
    #
    # A message still unread (-unread 1) is told once between this and the
    # catch-up's sweep of the unread (OnCatchupDone): a correction an
    # archive's page brought (-archive 1) is left to the sweep (EditLeft),
    # which tells the message as it is now; one told here (EditTold) the
    # sweep passes over. Both until the row is read (OnOwnRead).
    typevariable EditBurstUs 300000000
    variable EditAlerted {}
    # {jid ts} -> 1
    variable EditLeft {}
    variable EditTold {}
    method OnUnreadAgain {args} {
        array set opts {-jid "" -timestamp "" -at "" -mention 0 -unread 0 -archive 0}
        array set opts $args
        set jid $opts(-jid)
        set mention [expr {[string is true -strict $opts(-mention)] ? 1 : 0}]
        if {$jid eq "" || ![string is entier -strict $opts(-timestamp)]} return
        set now [tacky::clock microseconds]
        if {[string is entier -strict $opts(-at)] && $now - $opts(-at) >= $EditBurstUs} return
        set key [list $jid $opts(-timestamp)]
        if {$opts(-unread) && $opts(-archive)} {
            dict set EditLeft $key 1
            return
        }
        # The message's own alert is still to go (FireDelayed).
        if {[dict exists $Pending $key]} return
        if {[$client chats looking -jid $jid]} return
        if {![$self ShouldNotify $jid $mention] || [$self InGrace]} return
        dict for {k at} $EditAlerted {
            if {$now - $at >= $EditBurstUs} { dict unset EditAlerted $k }
        }
        if {[dict exists $EditAlerted $key]} return
        set msg [lindex [$self Store get ids $jid [list $opts(-timestamp)]] 0]
        if {$msg eq ""} return
        dict set EditAlerted $key $now
        if {$opts(-unread)} {
            dict set EditTold $key 1
            $self ToldAdd [dict create jid $jid ts $opts(-timestamp) mention $mention from [dict get $msg from_jid] \
                id [dict getdef $msg origin_id ""] server_id [dict getdef $msg server_id ""]]
        }
        set secret [$self IsSecret $jid]
        lassign [NoticeWords $secret [string is true -strict [dict getdef $msg spoiler 0]] \
            [dict getdef $msg spoiler_hint ""] [ContentPreview $msg]] body spoiler
        set nick [$self SenderName $jid [dict get $msg from_jid]]
        if {[styling::is_me $body]} { set body [styling::me_text $body $nick] }
        $client emit notify <Notify> -jid $jid -timestamp $opts(-timestamp) \
            -nick $nick -body $body \
            -unread [$self Store unreadCount $jid] \
            -mention $mention -silent 0 -spoiler $spoiler -quiet 1 -edited 1 {*}[if {!$secret} {FileOf $msg}] \
            -id [dict getdef $msg origin_id ""] \
            -server_id [dict getdef $msg server_id ""]
    }

    # A call nobody here answered (the file header): by the chat's mute,
    # at once. The logged row is history and alerts as none (OnNew); this
    # is the alert.
    method OnMissedCall {args} {
        array set opts {-sid "" -from "" -video 0 -reason "" -timestamp ""}
        array set opts $args
        set jid $opts(-from)
        if {$jid eq ""} return
        if {![$self ShouldNotify $jid 0]} return
        # Told by the call tier (client.tcl CallMissed), its row not filed yet.
        $self ToldLoad
        if {[dict exists $ToldSealed [::tacky::callinbox::told_call $ToldSalt [jid norm $jid] $opts(-sid)]]} return
        set ts $opts(-timestamp)
        if {$ts eq ""} { set ts [tacky::clock microseconds] }
        $client emit notify <MissedCall> -jid $jid -timestamp $ts \
            -nick [$self SenderName $jid $jid] \
            -sid $opts(-sid) -reason $opts(-reason) -video $opts(-video)
    }

    # Who to put on the notification: the room nick, or the contact's name
    # in a 1:1. The author module already owns that rule; since 1.2.17 a
    # 1:1 peer with no name is named by its local part (AuthorShownName).
    method SenderName {chatJid fromJid} {
        if {$fromJid eq ""} { return "" }
        set names [$client author get -chat $chatJid]
        return [AuthorShownName $names $fromJid [jid bare [$client cget -jid]]]
    }

    # Reading cancels anything still waiting out its delay. Dismissing an
    # alert already shown is the frontend's job, off the same event.
    method OnOwnRead {args} {
        array set opts {-jid "" -timestamp 0}
        array set opts $args
        set stale {}
        dict for {key token} $Pending {
            lassign $key jid ts
            if {$jid eq $opts(-jid) && $ts <= $opts(-timestamp)} {
                tacky::clock after cancel $token
                lappend stale $key
            }
        }
        foreach key $stale { dict unset Pending $key }
        foreach var {EditLeft EditTold} {
            foreach key [dict keys [set $var]] {
                lassign $key jid ts
                if {$jid eq $opts(-jid) && $ts <= $opts(-timestamp)} { dict unset $var $key }
            }
        }
    }

    # Another device of ours was in use at -at (microseconds, the stanza's
    # trusted stamp; "" for now): the grace period runs from then, unless
    # it is over already or an earlier word of the same device ran later.
    method OnElsewhere {args} {
        set now [tacky::clock milliseconds]
        set at [dict getdef $args -at ""]
        set atMs [expr {[string is wide -strict $at] ? min($at / 1000, $now) : $now}]
        if {$now - $atMs >= [$self GraceMs]} return
        if {$atMs > $ElsewhereAt} { set ElsewhereAt $atMs }
    }

    # The user is at this device (the file header): the grace period ends.
    method OnHere {args} {
        set ElsewhereAt 0
    }

    method GraceMs {} {
        set ms [tacky_setting_get $client notify_grace_ms]
        return [expr {[string is entier -strict $ms] ? $ms : $DefaultGraceMs}]
    }

    method InGrace {} {
        if {$ElsewhereAt == 0} { return 0 }
        return [expr {[tacky::clock milliseconds] - $ElsewhereAt < [$self GraceMs]}]
    }

    # Messages that arrived while we were away. No delay: there is no live
    # arrival to lose a race against.
    method OnCatchupDone {args} {
        array set opts {-jid "" -count 0}
        array set opts $args
        if {$opts(-jid) eq ""} {
            # The account's run is over. A chat it brought a correction to,
            # or an app's word to us, and no message is told of by no
            # <CatchupDone> of its own. A room still being read has one.
            set chats [lmap key [dict keys $EditLeft] {lindex $key 0}]
            if {[$client has webxdc]} {
                foreach jid [$client webxdc NoteChats] {
                    if {![string match {*\?join} $jid] || ![$client message RoomSyncing $jid]} { lappend chats $jid }
                }
            }
            foreach jid [lsort -unique $chats] { $self OnCatchupDone -jid $jid }
            return
        }
        if {[$client chats looking -jid $opts(-jid)]} {
            if {[$client has webxdc]} { $client webxdc NoteDone $opts(-jid) }
            return
        }
        if {[$self ReadPointsPending]} {
            dict set HeldChats $opts(-jid) 1
            $self ArmHeld
            return
        }
        # Newest first: what is to be told, CatchupBurstMax of them; the older
        # ones past that are passed over for good, as the burst told of them.
        # The policy is the chat's, so it is asked once for the rows that
        # mention us and once for the rest: {whether it tells, whether quiet}.
        set policy {}
        set alerts {}
        set secret [$self IsSecret $opts(-jid)]
        foreach row [$self Store unreadTail $opts(-jid) [$self Floor] $SweepMax] {
            lassign $row ts mention fromJid body attachments silent originId serverId \
                spoiler spoilerHint spans keyChanged
            if {![dict exists $policy $mention]} {
                dict set policy $mention [list [$self ShouldNotify $opts(-jid) $mention] \
                    [$self QuietFor $opts(-jid) $mention]]
            }
            lassign [dict get $policy $mention] tells quiet
            if {!$tells} continue
            set key [list $opts(-jid) $ts]
            if {[dict exists $EditTold $key]} continue
            # Passed by the alerts already (told before a correction named
            # us in it, or a later message told): told as the edit it is.
            set edited [expr {$mention && [dict exists $EditLeft $key]
                && $ts <= [dict getdef $LastAlerted $opts(-jid) 0]}]
            set file [if {!$secret && $spoiler ne "1"} {notice_file $attachments}]
            lassign [NoticeWords $secret [expr {$spoiler eq "1"}] $spoilerHint \
                [RowPreview $body $attachments $spans]] preview spoiler
            # The ids, as a live alert's (OnNew): a host that showed the
            # push for the message tells of it once.
            set alert [dict create jid $opts(-jid) ts $ts mention $mention \
                from $fromJid body $preview spoiler $spoiler \
                silent [expr {!$edited && $silent eq "1"}] \
                quiet [expr {$edited || $quiet}] edited $edited \
                file $file \
                id $originId server_id $serverId key_changed $keyChanged]
            if {!$edited && [$self ToldBefore $alert]} continue
            lappend alerts $alert
        }
        # What the chat's apps said to us, among its messages by their time,
        # after a message of the same one.
        set notes [$self AppAlerts $opts(-jid)]
        if {[llength $notes]} {
            set alerts [lmap a [lsort -integer -decreasing -index 0 \
                [lmap a [concat $notes $alerts] { list [dict get $a ts] $a }]] { lindex $a 1 }]
        }
        if {![$self InGrace]} {
            foreach alert [lrange $alerts $CatchupBurstMax end] {
                $self ToldAdd $alert
                $self AppDone $alert
            }
        }
        foreach alert [lreverse [lrange $alerts 0 $CatchupBurstMax-1]] { $self Notify $alert }
    }

    # Nothing older than the account's first connect ever alerts, so the
    # opening archive fetch stays silent.
    method OnReady {args} {
        if {[tacky_setting_get $client notify_floor] ne ""} return
        catch {
            [$client cget -owner] setting set \
                -key notify_floor -value [tacky::clock microseconds]
        }
    }

    # -- helpers --------------------------------------------------------

    method Store {args} {
        return [$client message messagestore {*}$args]
    }

    method Watermark {chatJid} {
        return [dict get [$self Store ownRead $chatJid] read_ts]
    }

    method Floor {} {
        return [tacky_setting_get $client notify_floor 0]
    }

    method Delay {} {
        set ms [tacky_setting_get $client notify_delay_ms]
        return [expr {[string is entier -strict $ms] ? $ms : $DefaultDelayMs}]
    }

    proc AsBool {value} {
        return [expr {$value in {1 true yes on}}]
    }

    proc PendingKey {alert} {
        return [list [dict get $alert jid] [dict get $alert ts]]
    }

    # Preview text, from a message dict and from a stored row respectively. An
    # attachment carries a caption in place of a body, and nothing at all when
    # the body was only the URL; a retracted row has no content to show.
    proc ContentPreview {msg} {
        if {![dict exists $msg content]} { return "" }
        set content [dict get $msg content]
        # A logged call has nothing to quote; the front end words it.
        if {[dict get $content type] eq "call"} { return "" }
        # A spoiler of spans-0.md over some of the words keeps them covered.
        # Its offsets are the row's words; a file's caption may come from
        # elsewhere (a caption sent apart, the file's own body), so it is
        # covered whole when the message has one.
        foreach key {body caption} {
            if {[dict exists $content $key]} {
                return [content::cover_spoilers [dict get $content $key] \
                    [dict getdef $msg spans ""] [expr {$key eq "body"}]]
            }
        }
        return ""
    }

    # The first file of message $msg as notice_file says it; {} for none, or
    # a spoiler's, which says nothing of what it holds (nor does a secret
    # chat's, IsSecret).
    proc FileOf {msg} {
        if {[dict getdef $msg spoiler 0] in {1 true}} { return {} }
        notice_file [dict getdef [dict getdef $msg content {}] attachments {}]
    }

    # A XEP-0382 spoiler's preview: its hint, else the word `Spoiler`
    # (the host may word it, by <Notify>'s `spoiler`).
    proc SpoilerPreview {hint} {
        if {$hint ne ""} { return $hint }
        return Spoiler
    }

    # A stored row's: its words, or its file's caption cut from them. The
    # spans are counted on the words, so the caption is covered whole when
    # a spoiler is among them (ContentPreview).
    proc RowPreview {body attachments {spans ""}} {
        if {[llength $attachments] == 0} { return [content::cover_spoilers $body $spans] }
        return [content::cover_spoilers [attachment_caption $body $attachments] $spans 0]
    }
}
