# tacky_chatsync - the account's per-chat mute policy, synced to its other
# devices through the sync store's open tier (sync.tcl): one entry per
# chat in libtacky's space `tacky`, key mute/<chat>
# (docs/protocol/sync-0.md section 7.4), since 1.4.0. Until 1.3.10 it
# was one whole list on a PEP node of its own (docs/protocol/mute-0.md),
# which is now only read once, to move it into the store (below).
#
# Drafts, pinned messages, chat styles and the publish flag were here until
# 1.3.0; they are the hosts' now, kept in the sync store (sync.tcl), and
# their old nodes are deleted once, unread (cleanup.tcl).
#
# The entry: key mute/<chat> (a bare JID, or room@service?join for a
# room), its value compact JSON, members in this order, absent ones left
# out (the old <chat/>'s attributes):
#
#   {"muted":true|false,"mentions":true|false,"quiet":true|false,
#    "until":"never"|"<RFC 3339>","back":"all|quiet|mentions|none",
#    "before":"all|quiet|mentions|none"}
#
#   quiet on every chat that is not muted (false too), never on a muted
#   one; until absent for no end; back only on a room's mute with an end:
#   the level it goes back to when the mute lapses (notify Back); before
#   (since 1.4.3) on a room's mute with an end or for good: the level the
#   room had before it was muted, where an unmute puts it (notify Before),
#   left out when it is not known. A device before 1.4.3 reads past it. Every
#   chat a policy was set for has an entry, an unmuted one too, since a
#   room's policy here comes before its bookmark's XEP-0492 setting
#   (notify ShouldNotify); a chat with none has no key and the default of
#   its kind (a room muted with mentions on, a 1:1 chat unmuted --
#   messagestore notifyPolicy). A secret chat's never has one.
#
# A change here (notify <Settings> that did not come from the store) puts
# that chat's entry (own_set); one from the store (watch, REMOTE 1) is
# applied through notify under the old list's rules per chat (ChatPolicy:
# an entry without quiet, back or before that otherwise equals the one here
# keeps this device's), and never written back; a tombstone puts the chat back
# to its kind's default. Concurrent changes of two chats on two devices
# both stay (the store merges per key; the old list kept one side). The
# store full ({TACKY SYNC FULL}) keeps the policy here, logged. A device
# without an OMEMO identity keeps the store local: its mutes no longer go
# out in clear, as the old list did. An anonymous account's stay here.
#
# The move (sync-0.md section 7.5), once per device (account setting
# sync_moved:mute), at a session's sync:<Settled> of the open tier;
# while the OMEMO identity is still being made it waits for the next:
#   1. When this device held a list before (a stamp chatsync_mutes_ts, or
#      mutes in the account's settings at start) or the tier holds no
#      moved/mute, https://ns.another.im/mute/0 is read once (OnOldRead)
#      under its 1.3.10 rules (OldPayload): a sealed list (signer usable)
#      only when its stamp is newer than the one here, and then whole --
#      a chat it lacks back to its default, a secret chat's mute kept; a
#      list in clear only by a device without an OMEMO identity that kept
#      no stamp. Anything else, or no answer but an error, changes nothing.
#      A read that failed (an error other than item-not-found: a timeout,
#      the stream gone) stops the move there: nothing put or marked, the
#      next session reads the node again.
#   2. Every chat of the list here is put at the list's stamp (the one
#      here without a list read, 1 without either), puts only; then every
#      mute/ entry of the store, tombstones too, is applied here.
#   3. moved/mute is written and the device marked (a full store: tried
#      again next session).
# The old node has no handler and no +notify, is never published, sealed
# again or read again; once moved its item is retracted, and again when a
# 1.3 device put one back (sync.tcl OldRun; that device's mutes come across
# when it updates).
#
# The mute policy itself lives in the notify module (per chat: muted,
# mentions, quiet, until); this module mirrors every explicit policy in
# the account's settings (key chatsync_mutes) so an offline start knows it.
#
# Verbs (also reachable as `chats mute|unmute`, chats.tcl):
#   tacky chatsync Mute    -acc A -jid J ?-until never|<seconds>|<RFC3339>?
#   tacky chatsync Unmute  -acc A -jid J
#
# Events: mute changes arrive as notify <Settings> (notify.tcl).

tacky::type tacky_chatsync {
    option -client -readonly yes

    # The old node, read once to move its list (the header).
    typevariable NS_MUTE  https://ns.another.im/mute/0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable MUTES_KEY chatsync_mutes
    # The old list's stamp here (microseconds): the last list sealed here
    # or applied from the node until 1.3.10.
    typevariable STAMP_KEY chatsync_mutes_ts
    # The store's keys, and the type the move marks.
    typevariable PREFIX mute/
    typevariable TYPE mute

    variable client
    # chat_jid -> {muted M mentions N until U ?quiet 1? ?back B? ?before B?},
    # U "" | never | epoch seconds
    variable Mutes {}
    # 1 while a policy from the store or the old list is being applied:
    # notify <Settings> then must not write it back.
    variable Applying 0
    # 1 when the account's settings held mutes at start: this device kept
    # a list before the move.
    variable HeldAtLoad 0
    # The serial of the move's old-node read under way, 0 for none.
    variable Moving 0
    variable MoveSerial 0
    # 0 when the old node held a list this device could not take (OnOldRead):
    # the node then stays.
    variable OldTook 1

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client bus subscribe $self notify:<Settings> [mymethod OnSettings]
        $client bus subscribe $self sync:<Settled> [mymethod OnSettled]
        if {[$client has sync]} {
            [$client sync tier open] watch $PREFIX [mymethod OnEntry]
        }
        $self Load
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    # -- persistence ----------------------------------------------------

    method Load {} {
        set Mutes {}
        set raw [$client setting get -key $MUTES_KEY]
        if {$raw ne "" && ![catch {dict size $raw}]} { set Mutes $raw }
        set HeldAtLoad [expr {[dict size $Mutes] > 0}]
        # The mirror is the offline truth for the policy the notify module
        # keeps in the message store; a policy set on another device while
        # this one was offline comes with the store's next read.
        set Applying 1
        dict for {jid pol} $Mutes {
            catch {
                $client notify SetBack $jid [dict getdef $pol back ""]
                $client notify SetBefore $jid [dict getdef $pol before ""]
                $client notify set -chat $jid -muted [dict get $pol muted] \
                    -mentions [dict get $pol mentions] -quiet [dict getdef $pol quiet 0] \
                    -until [dict get $pol until]
            }
        }
        set Applying 0
    }

    method SaveMutes {} {
        $client setting set -key $MUTES_KEY -value $Mutes
    }

    # -- mute ------------------------------------------------------------

    # Whether a policy was ever set for the chat (here or on another
    # device): notify's precedence puts it above a room's XEP-0492 setting.
    method hasPolicy {jid} { dict exists $Mutes $jid }

    # Every chat a policy was set for, rooms as room@service?join.
    method policyChats {} { dict keys $Mutes }

    # A room's mute is a mute: its mentions stop alerting too, and the
    # push lists hold it as muted rather than mentions-only (push.tcl
    # MuteLists, notify ownLevel) -- unless -mentions 1 (since 1.0.5) keeps
    # them through: muted with mentions, "mentions only", for the time
    # given. A room's mute with an end records the level the room had
    # (notify Back: `all` for every message, `mentions` for mentions only;
    # a mute over a mute that has not ended keeps the first one's), so it
    # lapses back to that and not to the room's default. Any mute of a room,
    # one for good too, records the level from before it was muted at all
    # (notify Before), for Unmute (below). A 1:1 chat's mentions flag plays no part in its
    # alerts (ownLevel) and is kept as it was; -mentions is ignored there.
    tackymethod Mute {args} {
        array set opts {-until never -mentions 0}
        array set opts $args
        set jid $opts(-jid)
        set pol [$client notify get -chat $jid]
        set until [UntilToEpoch $opts(-until)]
        if {[string match {*\?join} $jid]} {
            set mentions [AsBool $opts(-mentions)]
            set level [::tacky_notify::LevelOf $pol]
            set before [$self Earlier $jid]
            if {$before eq "" && [$client notify Until $jid] eq ""} { set before $level }
            set back ""
            if {[string is entier -strict $until]} {
                if {[string is entier -strict [$client notify Until $jid]]} {
                    set back [$client notify Back $jid]
                } else {
                    set back $level
                }
            }
            $client notify SetBack $jid $back
            $client notify SetBefore $jid $before
        } else {
            set mentions [dict get $pol mentions]
        }
        $client notify set -chat $jid -muted 1 -mentions $mentions -until $until
        return [$client notify get -chat $jid]
    }

    # Unmute puts a room back to the level it had before it was muted
    # (Earlier), whether the mute had an end or not, and to the kind's
    # default (tacky_notify::DefaultPolicy: mentions only) when no earlier
    # level is known; a 1:1 chat is unmuted. A room that is not muted, on
    # every message or quiet, stays as it is, so a second unmute, here or on
    # another device, does not take the level the first one brought back.
    tackymethod Unmute {args} {
        array set opts $args
        set jid $opts(-jid)
        # The read applies a lapse that is due.
        set pol [$client notify get -chat $jid]
        if {[string match {*\?join} $jid] && ![dict get $pol muted]} { return $pol }
        set to [::tacky_notify::BackPolicy $jid [$self Earlier $jid]]
        $client notify set -chat $jid -muted [dict get $to muted] \
            -mentions [dict get $to mentions] -quiet [dict getdef $to quiet 0] -until ""
        return [$client notify get -chat $jid]
    }

    # The level a muted room had before it was muted, "" when it is not known:
    # notify Before, else a timed mute's Back (one from before 1.4.3, or an
    # older device's). There `none` may stand for a mute for good under the
    # timed one, so it is no level to unmute to.
    method Earlier {jid} {
        set level [$client notify Before $jid]
        if {$level eq ""} {
            set level [$client notify Back $jid]
            if {$level eq "none"} { set level "" }
        }
        return $level
    }

    # never | <seconds from now> | RFC 3339 -> never | epoch seconds
    proc UntilToEpoch {until} {
        if {$until eq "" || $until eq "never"} { return never }
        if {[string is entier -strict $until]} {
            return [expr {[tacky::clock seconds] + $until}]
        }
        return [Rfc3339ToEpoch $until]
    }

    proc Rfc3339ToEpoch {stamp} {
        if {![catch {clock scan $stamp -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1} r]} { return $r }
        if {![catch {clock scan $stamp -format "%Y-%m-%dT%H:%M:%S" -gmt 1} r]} { return $r }
        error "not an RFC 3339 time: $stamp"
    }

    proc EpochToRfc3339 {secs} {
        return [clock format $secs -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]
    }

    # notify <Settings>: keep the mirror and, unless the change is one
    # being applied from the store, put the chat's entry.
    method OnSettings {args} {
        array set opts {-jid "" -muted 0 -mentions 1 -quiet 0 -until ""}
        array set opts $args
        if {$opts(-jid) eq ""} return
        set until $opts(-until)
        if {$until ni {"" never} && ![string is entier -strict $until]} {
            catch {set until [Rfc3339ToEpoch $until]}
        }
        dict set Mutes $opts(-jid) [dict create muted [AsBool $opts(-muted)] \
            mentions [AsBool $opts(-mentions)] until $until]
        if {[AsBool $opts(-quiet)]} { dict set Mutes $opts(-jid) quiet 1 }
        set back [$client notify Back $opts(-jid)]
        if {$back ne ""} { dict set Mutes $opts(-jid) back $back }
        set before [$client notify Before $opts(-jid)]
        if {$before ne ""} { dict set Mutes $opts(-jid) before $before }
        $self SaveMutes
        if {$Applying} return
        if {[$self Secret $opts(-jid)]} return
        $self Put $opts(-jid)
    }

    # -- the store ---------------------------------------------------------

    method Tier {} { $client sync tier open }

    # The chat's policy here into the store, at $ts (the store's clock
    # without one); 1 when it changed something there. A secret chat, a key
    # that is no chat and an anonymous account's put nothing; a refusal
    # (the store full) is logged and the policy stays here.
    method Put {jid {ts ""}} {
        if {![catch {$client anonymous} anon] && $anon} { return 0 }
        if {![dict exists $Mutes $jid] || ![IsChatJid $jid] || [$self Secret $jid]} { return 0 }
        set value [EntryJson [dict get $Mutes $jid]]
        if {[catch {[$self Tier] own_set $PREFIX$jid $value {*}$ts} r]} {
            jlog inform "chatsync: the mute of $jid stays on this device, not synced: $r"
            return 0
        }
        return $r
    }

    # A mirrored policy as the entry's JSON (the header).
    proc EntryJson {pol} {
        set until [dict get $pol until]
        set m [list muted [JsonBool [dict get $pol muted]] mentions [JsonBool [dict get $pol mentions]]]
        if {![dict get $pol muted]} { lappend m quiet [JsonBool [dict getdef $pol quiet 0]] }
        if {[string is entier -strict $until]} {
            lappend m until [::tacky::core::json::string [EpochToRfc3339 $until]]
            if {[dict getdef $pol back ""] ne ""} {
                lappend m back [::tacky::core::json::string [dict get $pol back]]
            }
        } elseif {$until eq "never"} {
            lappend m until [::tacky::core::json::string never]
        }
        if {$until ne "" && [dict getdef $pol before ""] ne ""} {
            lappend m before [::tacky::core::json::string [dict get $pol before]]
        }
        ::tacky::core::json::object {*}$m
    }

    proc JsonBool {b} { expr {[AsBool $b] ? "true" : "false"} }

    # The store's watch: an entry from another device (REMOTE 1) applied
    # here, a tombstone as the chat's default; this device's own writes
    # (REMOTE 0) are already here.
    method OnEntry {key entry remote} {
        if {!$remote} return
        set jid [string range $key [string length $PREFIX] end]
        if {![IsChatJid $jid] || [$self Secret $jid]} return
        if {[dict get $entry del]} {
            $self ApplyPolicies {} [list $jid]
            return
        }
        if {[catch {::tacky::core::json::parse -null "" [dict get $entry value]} v]
                || [catch {dict size $v}] || ![dict exists $v muted] || ![dict exists $v mentions]} {
            jlog inform "chatsync: the mute entry of $jid in the store was not read: not a mute"
            return
        }
        $self ApplyPolicies [dict create $jid [$self ChatPolicy $jid $v]] {}
    }

    # A chat's policy from what the store's entry or the old list's
    # <chat/> says ($attrs: muted mentions ?quiet? ?until? ?back? ?before?), under
    # the old list's rules: an end that is no time is none; quiet only on
    # a chat not muted, and an entry without it whose muted and mentions
    # equal this device's keeps the quiet here (a device older than 1.3.0
    # republishing the list); back only on a room's mute with an end, and
    # one left off by a device older than 1.0.5 keeps ours when the rest
    # is the same; before likewise, on a room's mute with an end or without,
    # left off by a device older than 1.4.3.
    method ChatPolicy {jid attrs} {
        set until [dict getdef $attrs until ""]
        if {$until ni {"" never}} {
            if {[catch {set until [Rfc3339ToEpoch $until]}]} { set until "" }
        }
        set pol [dict create muted [AsBool [dict get $attrs muted]] \
            mentions [AsBool [dict get $attrs mentions]] until $until]
        set mine [dict getdef $Mutes $jid ""]
        set same [expr {$mine ne "" && [dict get $mine muted] == [dict get $pol muted]
            && [dict get $mine mentions] == [dict get $pol mentions]}]
        set quiet [dict getdef $attrs quiet ""]
        if {$quiet eq "" && $same} { set quiet [dict getdef $mine quiet 0] }
        if {[AsBool $quiet] && ![dict get $pol muted]} { dict set pol quiet 1 }
        set back [dict getdef $attrs back ""]
        if {$back in {all quiet mentions none} && [string is entier -strict $until]
                && [string match {*\?join} $jid]} {
            dict set pol back $back
        } elseif {$back eq "" && $same && [dict getdef $mine back ""] ne ""
                && [dict get $mine until] eq $until} {
            dict set pol back [dict get $mine back]
        }
        set before [dict getdef $attrs before ""]
        if {$before in {all quiet mentions none} && $until ne "" && [string match {*\?join} $jid]} {
            dict set pol before $before
        } elseif {$before eq "" && $same && [dict getdef $mine before ""] ne ""
                && [dict get $mine until] eq $until} {
            dict set pol before [dict get $mine before]
        }
        return $pol
    }

    # $set (chat -> policy) applied through notify, and each chat of $gone
    # this device has a policy for back to its kind's default; neither is
    # written back to the store.
    method ApplyPolicies {set gone} {
        set Applying 1
        try {
            dict for {jid pol} $set {
                $client notify SetBack $jid [dict getdef $pol back ""]
                $client notify SetBefore $jid [dict getdef $pol before ""]
                $client notify set -chat $jid -muted [dict get $pol muted] \
                    -mentions [dict get $pol mentions] -quiet [dict getdef $pol quiet 0] \
                    -until [dict get $pol until]
                dict set Mutes $jid $pol
            }
            foreach jid $gone {
                if {![dict exists $Mutes $jid]} continue
                set room [string match {*\?join} $jid]
                $client notify set -chat $jid -muted $room -mentions 1 -quiet 0 -until ""
                dict unset Mutes $jid
            }
        } finally {
            set Applying 0
        }
        $self SaveMutes
    }

    # -- the move of the old list (the header) ---------------------------

    method OnSettled {args} {
        if {[dict getdef $args -tier ""] ne "open" || $Moving} return
        if {![catch {$client anonymous} anon] && $anon} return
        if {[$client sync moved $TYPE]} return
        # An identity being made: the store reads again once it is, and
        # a list sealed to this device opens only then.
        if {[dict getdef $args -state ""] eq "local"
                && ![catch {$client omemo identity_pending} p] && $p} return
        if {$HeldAtLoad || [$self StampOf] > 0 || ![$client sync was_moved open $TYPE]} {
            set Moving [incr MoveSerial]
            $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
                j items -node $NS_MUTE
            }] -command [mymethod OnOldRead $Moving]
            return
        }
        $self Move 0
    }

    method OnOldRead {serial stanza} {
        if {$serial != $Moving} return
        # A read that failed (a timeout, the stream gone, an error other
        # than item-not-found) says nothing of the node: nothing moves, the
        # next session reads it again (sync-0.md 7.5).
        if {[xsearch $stanza -get @type] eq "error"
                && [::xmpp::client::pte_seal::errorCondition $stanza] ne "item-not-found"} {
            set Moving 0
            jlog inform "chatsync: the old mute list was not read\
                ([::xmpp::client::pte_seal::errorCondition $stanza]); moved at the next session"
            return
        }
        set ts 0
        set OldTook 1
        if {[xsearch $stanza -get @type] ne "error"} {
            xsearch $stanza pubsub items item -script itemNode {
                set ts [$self OldApply $itemNode]
            }
        }
        catch {$client sync old_read $NS_MUTE $OldTook}
        $self Move $ts
    }

    # The old list's item applied here as 1.3.10 applied it; the list's
    # stamp when it was (0 for one in clear), else 0.
    method OldApply {itemNode} {
        lassign [$self OldPayload $itemNode] status chatsNode ts
        if {$status ne "apply"} {
            if {$status ne "older"} { set OldTook 0 }
            return 0
        }
        set remote {}
        xsearch $chatsNode chat -script chatNode {
            set jid [xsearch $chatNode -get @jid]
            if {![IsChatJid $jid] || [$self Secret $jid]} continue
            set attrs {}
            foreach a {muted mentions quiet until back} {
                set v [xsearch $chatNode -get @$a]
                if {$v ne "" || $a in {muted mentions}} { dict set attrs $a $v }
            }
            dict set remote $jid [$self ChatPolicy $jid $attrs]
        }
        set gone {}
        foreach jid [dict keys $Mutes] {
            if {![dict exists $remote $jid] && ![$self Secret $jid]} { lappend gone $jid }
        }
        $self ApplyPolicies $remote $gone
        return [expr {$ts > 0 ? $ts : 0}]
    }

    # Every chat of the list here into the store at the list's stamp, then
    # every mute/ entry of the store applied here, then the tier marked.
    method Move {ts} {
        set Moving 0
        if {$ts <= 0} { set ts [$self StampOf] }
        if {$ts <= 0} { set ts 1 }
        set put 0
        foreach jid [dict keys $Mutes] {
            if {[$self Put $jid $ts]} { incr put }
        }
        foreach {key entry} [[$self Tier] own_list $PREFIX -deleted 1] {
            $self OnEntry $key $entry 1
        }
        if {[catch {$client sync mark_moved open $TYPE} err]} {
            jlog inform "chatsync: the mute list's move is tried again next session: $err"
            return
        }
        jlog inform "chatsync: the mute list moved into the sync store ($put chat(s) put)"
    }

    # Whether this device has an OMEMO identity to check with, or will
    # have (a fresh install whose identity is still being made): such a
    # device takes no list in clear.
    method Sealing {} {
        if {[catch {$client omemo handle} h]} { return 0 }
        if {$h ne ""} { return 1 }
        expr {![catch {$client omemo identity_pending} p] && $p}
    }

    # The old list's stamp here, 0 for none.
    method StampOf {} {
        set raw [$client setting get -key $STAMP_KEY]
        if {![string is entier -strict $raw] || $raw <= 0} { return 0 }
        # One too far ahead (kept before 1.4.0 bounded stamps): lowered, saved.
        set h [::xmpp::client::pte_seal::healed $raw]
        if {$h != $raw} { catch {$client setting set -key $STAMP_KEY -value $h} }
        return $h
    }

    # The old node's item as 1.3.10 applied it: {apply CHATS TS} for the
    # <chats/> its PTE envelope opened to, stamped TS, or that it carries
    # in clear (TS 0); {older "" 0} for one no newer than the list here;
    # {skip "" 0} for anything else, logged with one fixed
    # reason, never the content.
    #
    # The replay rule: a sealed list is applied only when its stamp, which
    # the signature covers, is newer than the one here, so the server
    # cannot hand back an older list of ours. What carries no stamp -- a
    # list in clear, an item with neither -- is applied only while no stamp
    # is kept here and this device has no OMEMO identity: the server can
    # write one of those as it likes. An item with neither is no list.
    method OldPayload {itemNode} {
        set what "the mute list"
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc eq ""} {
            if {[$self StampOf] > 0} {
                jlog inform "chatsync: $what on the server was ignored: not stamped, and a newer list was read here"
                return {skip "" 0}
            }
            if {[$self Sealing]} {
                jlog inform "chatsync: $what on the server was ignored: not sealed, and this device seals"
                return {skip "" 0}
            }
            set chats [lindex [xsearch $itemNode chats -ns $NS_MUTE] 0]
            if {$chats eq ""} { return {skip "" 0} }
            return [list apply $chats 0]
        }
        if {[catch {$client pte_seal pteEnvelope $enc} sealed]} {
            jlog inform "chatsync: $what on the server was refused: $sealed"
            return {skip "" 0}
        }
        set ts [::xmpp::client::pte_seal::stampOf $sealed]
        if {$ts <= 0} {
            jlog inform "chatsync: $what on the server was refused: no stamp"
            return {skip "" 0}
        }
        if {[::xmpp::client::pte_seal::tooFar $ts]} {
            jlog inform "chatsync: $what on the server was refused: stamped too far ahead"
            return {skip "" 0}
        }
        if {$ts <= [$self StampOf]} {
            jlog debug "chatsync: $what on the server is no newer than the one here (stamp $ts), not applied"
            return {older "" 0}
        }
        if {[catch {$client pte_seal openPte $NS_MUTE [xsearch $itemNode -get @id] $enc} r opts]} {
            if {[lindex [dict get $opts -errorcode] 1] eq "UNREADABLE"} {
                jlog debug "chatsync: $what on the server is not readable here: $r"
            } else {
                jlog inform "chatsync: $what on the server was refused: $r"
            }
            return {skip "" 0}
        }
        if {[catch {::tacky::core::xml::parse [lindex $r 1]} payload]
                || [dict get $payload tag] ne "chats" || [dict get $payload ns] ne $NS_MUTE} {
            jlog inform "chatsync: $what on the server was not read: not a <chats/> of $NS_MUTE"
            return {skip "" 0}
        }
        return [list apply $payload $ts]
    }

    # -- secret chats (otr.tcl, mtproto.tcl) ---------------------------------
    #
    # A secret chat's mute is this device's
    # alone: kept and applied here like any chat's, never in the store, and
    # kept through the old list's move, which never names one.

    method Secret {jid} {
        expr {[$client privateChat $jid] ne ""}
    }

    # `otr forget`, `mtproto forget`, a room's private chat following its
    # occupant (message.tcl MovePmChat): the chat's mute goes with it, from
    # the store too (a tombstone, when it has an entry there).
    method forgetChat {jid} {
        if {[dict exists $Mutes $jid]} {
            dict unset Mutes $jid
            $self SaveMutes
        }
        if {[IsChatJid $jid] && [$client has sync]
                && ([catch {$client anonymous} anon] || !$anon)} {
            catch {[$self Tier] own_delete $PREFIX$jid}
        }
        catch {$client message messagestore setNotifyPolicy $jid 0 1}
        if {[$client has chats]} { catch {$client chats ForgetShared $jid} }
    }

    proc IsRoomKey {jid} {
        regexp {\?join$} $jid
    }

    # A room (room@service?join) or a room's private chat (room@service/nick).
    proc IsRoomJid {id} {
        expr {[string match {*\?join} $id] || [string first / $id] >= 0}
    }

    proc IsChatJid {id} {
        regsub {\?join$} $id {} bare
        expr {$bare ne "" && ![IsNamespace $bare] && [jid valid $bare]}
    }

    # A node namespace in an item id's place (urn:xmpp:*, ours under
    # https://ns.another.im/): never a chat.
    proc IsNamespace {id} {
        expr {[string match -nocase urn:* $id] || [string match -nocase https://* $id]}
    }

    proc AsBool {value} {
        return [expr {$value in {1 true yes on}}]
    }
}
