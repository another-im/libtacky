# tacky_chatsync - the account's per-chat mute policy, synced to its other
# devices through a private PEP node (docs/protocol/mute-0.md), the item
# sealed under our PTE mechanism https://ns.another.im/sealed/1 (pte_seal.tcl,
# whose header says how an item is sealed, signed and read, and why).
#
# Drafts, pinned messages, chat styles and the publish flag were here until
# 1.3.0; they are the hosts' now, kept in the sync store (sync.tcl), and
# their old nodes are moved there once (syncmigrate.tcl).
#
# A device without an OMEMO identity (or a build without OMEMO) cannot seal:
# its mute list is published in clear, the element itself as the item's
# payload, as before PTE. A device that joins later reads it once a device
# of ours that can seals it again to it (pte_seal.tcl, sealing again);
# until then it publishes no mute list over the account's: a chat muted
# there meanwhile is held, and goes up over the account's list once that
# list is read here, its other chats kept. Since an event can be missed, a
# read that found the list sealed to other devices only reads the node
# again after pte_seal's REFETCH_MS (Refetch).
#
# The node:
#
#   https://ns.another.im/mute/0    one item, id `current`, the whole list each time:
#       <chats xmlns='https://ns.another.im/mute/0'>
#         <chat jid='J' muted='0|1' mentions='0|1' ?quiet='1'? until='never|RFC3339'
#               back='all|quiet|mentions|none'/>...
#       </chats>
#     quiet (since 1.3.0) on every chat not muted, 1 for a quiet one (notify
#     Quiet), 0 otherwise; a list without it is an older device's, and a
#     chat it did not change keeps the quiet this device has.
#     back (since 1.0.5, all|mentions|none; quiet since 1.3.0) only on a
#     room's mute with an end: the level the room goes back to when it lapses (notify Back);
#     without it, as an older device writes and reads it, the room's
#     default -- save that an entry the same as ours but for a missing
#     back (an older device republishing the list) keeps ours.
#     sealed under PTE (the item's stamp: when it was published, past the
#     stamp here). A chat that is not listed has the default policy (a room
#     starts muted with mentions on, a 1:1 chat unmuted -- messagestore
#     notifyPolicy). Last writer wins; the list is small. A sealed
#     list is applied only when its stamp is newer than the one
#     kept here (setting chatsync_mutes_ts: the last list sealed here or
#     applied), so the server cannot replay an older one of ours; what
#     carries no stamp -- a list in clear (a device without OMEMO, or
#     before v1.0.0-alpha5), an item with neither a PTE element nor a
#     <chats/>, a purge -- is applied only while no stamp is kept here, and
#     empties the list for the latter two. A PTE element refused or not
#     readable here changes nothing.
#
# Published XEP-0223 style (access_model whitelist, persist_items true) so
# only the account's own devices read it, in our caps with +notify, read
# once on <Ready>.
#
# The mute policy itself lives in the notify module (per chat: muted,
# mentions, until); this module mirrors every explicit policy in the
# account's settings (key chatsync_mutes) so an offline start knows it, and
# republishes the list whenever notify <Settings> reports a change that did
# not come from PEP.
#
# Verbs (also reachable as `chats mute|unmute`, chats.tcl):
#   tacky chatsync Mute    -acc A -jid J ?-until never|<seconds>|<RFC3339>?
#   tacky chatsync Unmute  -acc A -jid J
#
# Events: mute changes arrive as notify <Settings> (notify.tcl).

tacky::type tacky_chatsync {
    option -client -readonly yes

    typevariable NS_MUTE  https://ns.another.im/mute/0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable MUTE_ITEM current
    typevariable MUTES_KEY chatsync_mutes
    # node -> the account setting its list's stamp is kept under.
    typevariable STAMP_KEYS {https://ns.another.im/mute/0 chatsync_mutes_ts}

    variable client
    # chat_jid -> {muted M mentions N until U}, U "" | never | epoch seconds
    variable Mutes {}
    # node -> the stamp of the list here (microseconds): the last one sealed
    # here or applied from the node; 0 for none yet. A list on the node is
    # applied only when newer (StatePayloadIn).
    variable Stamps {}
    # 1 while a remote list is being applied: notify <Settings> then must
    # not republish what was just read.
    variable Applying 0
    # 1 once this connection logged that the server keeps nothing private.
    variable NoPepLogged 0
    # 1 once this connection logged that the mute list went out in clear
    # for want of an OMEMO identity.
    variable PlainLogged 0
    # node -> what this connection knows of the list on the server: pending
    # (not read yet), unreadable (an item there is not sealed to this
    # device), known (read, absent, or one we may replace). Nothing is
    # published over a list not known: a device that joined later would
    # replace the account's whole list with its own few entries, which the
    # others take as the truth. A node not in the dict (no <Ready> yet) is
    # published to.
    variable NodeState {}
    # The chats whose mute policy changed here while the node's list was
    # not known: put back over that list once it is, and published.
    variable HeldMutes {}
    # node -> the device of ours that signed the item there that is not
    # readable here (UnreadableSigner): what is held goes up over the item
    # once that device is no longer one of ours.
    variable UnreadSigner {}
    # What the last read or event could not open, kept to be opened again
    # when our own devices change (Reread) in place of a second fetch of the
    # same bytes: node -> its item. A newer item comes as the node's event.
    variable KeptItems {}
    # The pending re-read of what was not readable (after idle); "" for none.
    variable RereadToken ""
    # A read that found an item sealed to other devices of ours only reads
    # its node again after pte_seal's REFETCH_MS, once each a connection
    # (Refetch); the timer and the tries.
    variable RefetchToken ""
    variable Refetches 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NS_MUTE -own-only [mymethod OnMuteEvent]
        $client caps addFeature $NS_MUTE+notify
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self notify:<Settings> [mymethod OnSettings]
        $client bus subscribe $self omemo:<TrustList> [mymethod OnTrustList]
        $client bus subscribe $self omemo:<SelfReady> [mymethod OnSelfReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self <Interrupted> [mymethod OnDown]
        # pte_seal seals its item again for an own device that joins.
        $client pte_seal resealable $NS_MUTE 1
        $self Load
    }

    destructor {
        tacky::clock after cancel $RereadToken
        tacky::clock after cancel $RefetchToken
        catch {$client pubsub unhandler $NS_MUTE}
        catch {$client bus unsubscribe $self}
    }

    # -- persistence ----------------------------------------------------

    method Load {} {
        set Mutes {}
        set raw [$client setting get -key $MUTES_KEY]
        if {$raw ne "" && ![catch {dict size $raw}]} { set Mutes $raw }
        set Stamps {}
        dict for {node key} $STAMP_KEYS {
            set raw [$client setting get -key $key]
            dict set Stamps $node [expr {[string is entier -strict $raw] && $raw > 0 ? $raw : 0}]
        }
        # The mirror is the offline truth for the policy the notify module
        # keeps in the message store; a policy set on another device while
        # this one was offline is applied at the next PEP read.
        set Applying 1
        dict for {jid pol} $Mutes {
            catch {
                $client notify SetBack $jid [dict getdef $pol back ""]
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

    # -- ready: read the node --------------------------------------------

    method OnReady {args} {
        set NoPepLogged 0
        set PlainLogged 0
        dict set NodeState $NS_MUTE pending
        tacky::clock after cancel $RereadToken
        set RereadToken ""
        tacky::clock after cancel $RefetchToken
        set RefetchToken ""
        set Refetches 0
        set KeptItems {}
        # An anonymous account has no chat state of its own in PEP (since
        # 1.3.0-rc1).
        if {![catch {$client anonymous} anon] && $anon} return
        $self Read $NS_MUTE OnMuteResult
    }

    method OnDown {args} {
        tacky::clock after cancel $RefetchToken
        set RefetchToken ""
    }

    # The node fetched again a while after a read found its item sealed to
    # other devices of ours only; nothing once a read opened it.
    method ScheduleRefetch {} {
        if {$RefetchToken ne ""} return
        set delays $::xmpp::client::pte_seal::REFETCH_MS
        if {$Refetches >= [llength $delays]} return
        set RefetchToken [tacky::clock after [lindex $delays $Refetches] [mymethod Refetch]]
        incr Refetches
    }

    method Refetch {} {
        set RefetchToken ""
        if {[dict getdef $NodeState $NS_MUTE ""] eq "unreadable"} { $self Read $NS_MUTE OnMuteResult }
    }

    method Read {node handler} {
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $node
        }] -command [mymethod $handler]
    }

    # Our own devices changed (a key in, a device's trust): what was not
    # readable here may be now, so it is read again, once per turn.
    method OnTrustList {args} {
        if {$RereadToken ne "" || ![dict exists $args -jid]} return
        if {[jid norm [dict get $args -jid]] ne [$client bare]} return
        set RereadToken [tacky::clock after idle [mymethod Reread]]
    }

    # Our own device list was applied: what an own device no longer listed
    # sealed and this device could not read is read again, and taken as
    # the server's no more (UnreadableSigner).
    method OnSelfReady {args} {
        if {$RereadToken ne ""} return
        set RereadToken [tacky::clock after idle [mymethod Reread]]
    }

    # What was not readable is opened again from the item kept, never
    # fetched again; a node not readable with nothing kept is read.
    method Reread {} {
        set RereadToken ""
        if {[dict getdef $NodeState $NS_MUTE ""] ne "unreadable"} return
        if {![dict exists $KeptItems $NS_MUTE]} {
            $self Read $NS_MUTE OnMuteResult
            return
        }
        set item [dict get $KeptItems $NS_MUTE]
        dict unset KeptItems $NS_MUTE
        $self MutesState {*}[$self ApplyMuteItem $item]
    }

    method Known {node} {
        expr {![dict exists $NodeState $node] || [dict get $NodeState $node] eq "known"}
    }

    # A list not readable here (sealed by an own device still listed, but
    # not to this one) holds what changes here until another device seals
    # it again to this one (a device that connects seals for the
    # devices its item misses). One that never does -- the phone the user
    # replaced -- is listed for PruneIdleOwn's 30 days, or until the user
    # removes it: once its device is no longer one of ours (the own list
    # does not name it), the item is nobody's, and what is held goes up
    # over it, merged with the list here. Never on a timer: the lists
    # replace whole, so a list published over one this device never read
    # resets every entry it lacks on every other device. $signer is the
    # item's signing
    # device ("" when unknown); the state the node is in after it.
    method UnreadableSigner {node state signer} {
        if {$state ne "unreadable"} {
            dict unset UnreadSigner $node
            return $state
        }
        if {$signer ne ""} { dict set UnreadSigner $node $signer }
        set signer [dict getdef $UnreadSigner $node ""]
        if {$signer eq "" || [catch {$client omemo handle} h] || $h eq "" || [$h mayBeOwn $signer]} {
            return unreadable
        }
        set held $HeldMutes
        jlog inform "chatsync: the mute list on the server\
            was sealed by a device of ours no longer listed ($signer) and is not readable here;\
            [llength $held] chat(s) changed here go up over it"
        dict unset UnreadSigner $node
        return known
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
    # lapses back to that and not to the room's default. Unmute lands on
    # the default (below). A 1:1 chat's mentions flag plays no part in its
    # alerts (ownLevel) and is kept as it was; -mentions is ignored there.
    tackymethod Mute {args} {
        array set opts {-until never -mentions 0}
        array set opts $args
        set jid $opts(-jid)
        set pol [$client notify get -chat $jid]
        set until [UntilToEpoch $opts(-until)]
        if {[string match {*\?join} $jid]} {
            set mentions [AsBool $opts(-mentions)]
            set back ""
            if {[string is entier -strict $until]} {
                if {[string is entier -strict [$client notify Until $jid]]} {
                    set back [$client notify Back $jid]
                } elseif {![dict get $pol muted] && [dict getdef $pol quiet 0]} {
                    set back quiet
                } elseif {![dict get $pol muted]} {
                    set back all
                } elseif {[dict get $pol mentions]} {
                    set back mentions
                } else {
                    set back none
                }
            }
            $client notify SetBack $jid $back
        } else {
            set mentions [dict get $pol mentions]
        }
        $client notify set -chat $jid -muted 1 -mentions $mentions -until $until
        return [$client notify get -chat $jid]
    }

    # Unmute lands on the kind's default (tacky_notify::DefaultPolicy): a
    # 1:1 chat unmuted, a room muted with mentions through -- the room was
    # never on "every message" before the mute, and a mute's lapse ends the
    # same way (notify.tcl OwnPolicy). A room that should alert on all of
    # its traffic is set so with `notify set -muted 0`.
    tackymethod Unmute {args} {
        array set opts $args
        set jid $opts(-jid)
        set default [::tacky_notify::DefaultPolicy $jid]
        $client notify set -chat $jid -muted [dict get $default muted] \
            -mentions [dict get $default mentions] -quiet 0 -until ""
        return [$client notify get -chat $jid]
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

    # notify <Settings>: keep the mirror and, unless the change is the one
    # we are applying from PEP, publish the list.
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
        $self SaveMutes
        if {$Applying} return
        if {[$self Secret $opts(-jid)]} return
        if {![$self Known $NS_MUTE]} {
            set HeldMutes [lsort -unique [concat $HeldMutes [list $opts(-jid)]]]
            return
        }
        $self PublishMutes
    }

    # A mute whose end has passed goes out as what the lapse made of it
    # (notify get, the expiry applied: the kind's default, or the level the
    # room had before, back), never as the mute it was with the end cut
    # off, which another device would read as a mute for good; the mirror
    # follows. A mute still running carries its back.
    method PublishMutes {} {
        # An anonymous account's mutes stay on this device.
        if {![catch {$client anonymous} anon] && $anon} return
        set now [tacky::clock seconds]
        set lapsed 0
        set node [j chats -ns $NS_MUTE {
            dict for {jid pol} $Mutes {
                if {[$self Secret $jid]} continue
                set until [dict get $pol until]
                if {[string is entier -strict $until]} {
                    if {$until <= $now} {
                        set pol [$client notify get -chat $jid]
                        dict set pol until ""
                        dict unset pol back
                        # The mirror keeps quiet only when it is on (OnSettings).
                        if {![dict getdef $pol quiet 0]} { dict unset pol quiet }
                        dict set Mutes $jid $pol
                        set lapsed 1
                        set until ""
                    } else {
                        set until [EpochToRfc3339 $until]
                    }
                }
                set attrs [list -jid $jid -muted [dict get $pol muted] -mentions [dict get $pol mentions]]
                # quiet on every chat that is not muted, 0 too: a list
                # without it is an older device's (ApplyMuteItem).
                if {![dict get $pol muted]} { lappend attrs -quiet [dict getdef $pol quiet 0] }
                if {$until ne ""} { lappend attrs -until $until }
                if {$until ni {"" never} && [dict getdef $pol back ""] ne ""} {
                    lappend attrs -back [dict get $pol back]
                }
                j chat {*}$attrs
            }
        }]
        if {$lapsed} { $self SaveMutes }
        set payload [$self StatePayloadOut $NS_MUTE $node]
        $client pubsub publishPrivate $NS_MUTE [j item -id $MUTE_ITEM { j #as-is $payload }] \
            [::xmpp::client::pte_seal::privateOptions 1] [mymethod OnPublishResult mutes]
    }

    # What goes in the item of a single-item state node (mutes, pins):
    # $payload sealed under PTE (pte_seal seal) when this device has an OMEMO
    # identity to seal with, else $payload in clear -- said once a
    # connection -- so a device without OMEMO does not lose the sync.
    #
    # Sealed, the list is stamped past both the clock and the stamp here (a
    # list applied from a device whose clock runs ahead), and that is the
    # stamp here now: the node's list goes back to being applied only when
    # newer.
    method StatePayloadOut {node payload} {
        set ts [expr {max([tacky::clock microseconds], [$self StampOf $node] + 1)}]
        set sealed [$client pte_seal seal $node $MUTE_ITEM $ts \
            [::tacky::core::xml::write $payload]]
        if {$sealed ne ""} {
            $self SetStamp $node $ts
            return $sealed
        }
        if {!$PlainLogged} {
            set PlainLogged 1
            jlog inform "chatsync: the mute list goes out unsealed: no OMEMO identity to seal them with"
        }
        return $payload
    }

    # Whether this device has an OMEMO identity to seal and check with.
    # ... or will seal: a fresh install whose OMEMO identity is still being
    # made (its own lists not answered yet) takes no cleartext list either,
    # since its first change would seal and sign it for every device.
    method Sealing {} {
        if {[catch {$client omemo handle} h]} { return 0 }
        if {$h ne ""} { return 1 }
        expr {![catch {$client omemo identity_pending} p] && $p}
    }

    # The stamp of $node's list here, 0 for none; and setting it, kept in
    # the account's settings.
    method StampOf {node} { dict getdef $Stamps $node 0 }

    method SetStamp {node ts} {
        dict set Stamps $node $ts
        $client setting set -key [dict get $STAMP_KEYS $node] -value $ts
    }

    # The payload of an item of a single-item state node as this device
    # applies it: {apply NODE TS} for the <$tag/> of $node's namespace the
    # item's PTE envelope opened to, stamped TS, or that it carries in clear
    # (an older client's, or a device's without OMEMO: TS 0); {apply "" 0}
    # for an item with neither, or none at all ($itemNode "": a purge), the
    # list emptied; {skip "" 0} for an envelope that was refused or does
    # not open here, which changes nothing (logged with one fixed reason,
    # never the content), {unreadable "" 0} for one that is merely not
    # sealed to this device.
    #
    # The replay rule (as the synced lists', pte_seal.tcl): a sealed list is
    # applied only when its stamp, which the signature covers, is newer than
    # the one here, so the server cannot hand back an older list of ours (an
    # "unmute" from before the mute); an equal one is ours, or the same list
    # sealed again for a new device. What carries no stamp -- a list in
    # clear, an item with neither, a purge -- is applied only while no stamp
    # is kept here and this device has no OMEMO identity: a device that has
    # read or sealed a list has nothing older to learn from one, one that
    # seals would sign what it took for every device, and the server can
    # write one of those as it likes. Either ignored is {skip}; one
    # unstamped is logged.
    method StatePayloadIn {node itemNode tag what} {
        set enc [expr {$itemNode eq "" ? "" : [::xmpp::client::pte::find $itemNode]}]
        if {$enc eq ""} {
            if {[$self StampOf $node] > 0} {
                jlog inform "chatsync: $what on the server was ignored: not stamped, and a newer list was read here"
                return {skip "" 0}
            }
            # A device with an OMEMO identity seals its own lists, and the
            # next change here would seal, stamp and sign whatever it took
            # in clear for every device: a list in clear, an empty item or
            # a purge, which the server can write as it likes, is never
            # taken here, stamp or none.
            if {[$self Sealing]} {
                jlog inform "chatsync: $what on the server was ignored: not sealed, and this device seals"
                return {skip "" 0}
            }
            if {$itemNode eq ""} { return {apply "" 0} }
            return [list apply [lindex [xsearch $itemNode $tag -ns $node] 0] 0]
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
        if {$ts <= [$self StampOf $node]} {
            # Every drop is logged, as the others are: a replay of an older list,
            # or the one here again.
            if {$ts < [$self StampOf $node]} {
                jlog debug "chatsync: $what on the server is older than the one here (stamp $ts), not applied"
            } else {
                jlog debug "chatsync: $what on the server is the one here (stamp $ts), not applied again"
            }
            return {skip "" 0}
        }
        if {[catch {$client pte_seal openPte $node [xsearch $itemNode -get @id] $enc} r opts]} {
            if {[lindex [dict get $opts -errorcode] 1] eq "UNREADABLE"} {
                jlog debug "chatsync: $what on the server is not readable here: $r"
                if {![$client pte_seal sealedToMe $sealed]} { $self ScheduleRefetch }
                # Its signing device, for UnreadableSigner.
                set by [xsearch [lindex [xsearch $sealed sig] 0] -get @by]
                if {![::xmpp::client::pte_seal::isDeviceId $by]} { set by "" }
                return [list unreadable $by 0]
            } else {
                jlog inform "chatsync: $what on the server was refused: $r"
            }
            return {skip "" 0}
        }
        set xml [lindex $r 1]
        if {[catch {::tacky::core::xml::parse $xml} payload]
                || [dict get $payload tag] ne $tag || [dict get $payload ns] ne $node} {
            jlog inform "chatsync: $what on the server was not read: not a <$tag/> of $node"
            return {skip "" 0}
        }
        return [list apply $payload $ts]
    }

    method OnPublishResult {what stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        set condition [::xmpp::client::pte_seal::errorCondition $stanza]
        # No PEP, or none we may keep private: local-only, said once.
        if {$condition in {feature-not-implemented service-unavailable}} {
            if {$NoPepLogged} return
            set NoPepLogged 1
        }
        jlog inform "chatsync: could not publish $what: $condition"
    }

    method OnMuteResult {stanza} {
        set state known
        if {[xsearch $stanza -get @type] ne "error"} {
            xsearch $stanza pubsub items item -script itemNode {
                set state [$self ApplyMuteItem $itemNode]
            }
        }
        $self MutesState {*}$state
    }

    # The node's list is now known, or not readable here: what changed here
    # meanwhile goes up once it is known.
    method MutesState {state {signer ""}} {
        set state [$self UnreadableSigner $NS_MUTE $state $signer]
        dict set NodeState $NS_MUTE $state
        if {$state ne "known" || ![llength $HeldMutes]} return
        set HeldMutes {}
        $self PublishMutes
    }

    method OnMuteEvent {stanza} {
        set eventNodes [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event]
        if {[llength $eventNodes] == 0} return
        set eventNode [lindex $eventNodes 0]
        # The list emptied or gone: every chat back to its kind's default.
        if {[llength [xsearch $eventNode purge]] || [llength [xsearch $eventNode delete]]} {
            $self MutesState {*}[$self ApplyMuteItem {}]
            return
        }
        xsearch $eventNode items item -script itemNode {
            $self MutesState {*}[$self ApplyMuteItem $itemNode]
        }
    }

    # The remote list is the truth: every listed chat takes its policy, and
    # a chat we listed that the remote no longer lists returns to the
    # default of its kind (a room muted with mentions, a 1:1 chat unmuted).
    # An entry whose jid is no chat JID is dropped: the list goes on to the
    # push server (push.tcl) and into the account's settings as it is.
    # A chat changed here while the list was not known keeps its policy
    # (HeldMutes). The node's state after it (MutesState).
    method ApplyMuteItem {itemNode} {
        lassign [$self StatePayloadIn $NS_MUTE $itemNode chats "the mute list"] status chatsNode ts
        dict unset KeptItems $NS_MUTE
        if {$status eq "unreadable"} {
            dict set KeptItems $NS_MUTE $itemNode
            return [list unreadable $chatsNode]
        }
        if {$status ne "apply"} { return known }
        if {$ts > 0} { $self SetStamp $NS_MUTE $ts }
        set remote {}
        if {$chatsNode ne ""} {
            xsearch $chatsNode chat -script chatNode {
                set jid [xsearch $chatNode -get @jid]
                if {![IsChatJid $jid]} continue
                set until [xsearch $chatNode -get @until]
                if {$until ni {"" never}} {
                    if {[catch {set until [Rfc3339ToEpoch $until]}]} { set until "" }
                }
                dict set remote $jid [dict create \
                    muted [AsBool [xsearch $chatNode -get @muted]] \
                    mentions [AsBool [xsearch $chatNode -get @mentions]] \
                    until $until]
                # quiet (since 1.3.0): only on a chat that is not muted. A
                # device older than it leaves the attribute off when it
                # republishes the list: a chat it did not change keeps the
                # quiet this device has.
                set quiet [xsearch $chatNode -get @quiet]
                if {$quiet eq "" && [dict exists $Mutes $jid]} {
                    set mine [dict get $Mutes $jid]
                    if {[dict get $mine muted] == [dict get $remote $jid muted]
                            && [dict get $mine mentions] == [dict get $remote $jid mentions]} {
                        set quiet [dict getdef $mine quiet 0]
                    }
                }
                if {[AsBool $quiet] && ![dict get $remote $jid muted]} {
                    dict set remote $jid quiet 1
                }
                set back [xsearch $chatNode -get @back]
                if {$back in {all quiet mentions none} && [string is entier -strict $until]
                        && [string match {*\?join} $jid]} {
                    dict set remote $jid back $back
                } elseif {$back eq "" && [dict exists $Mutes $jid]} {
                    # A device older than back republishes the whole list
                    # (a mute of some other chat) with it left off: a mute
                    # it did not change keeps the back this device has.
                    set mine [dict get $Mutes $jid]
                    if {[dict getdef $mine back ""] ne ""
                            && [dict get $mine muted] == [dict get $remote $jid muted]
                            && [dict get $mine mentions] == [dict get $remote $jid mentions]
                            && [dict get $mine until] eq $until} {
                        dict set remote $jid back [dict get $mine back]
                    }
                }
            }
        }
        foreach jid $HeldMutes {
            if {[dict exists $Mutes $jid]} { dict set remote $jid [dict get $Mutes $jid] }
        }
        dict for {jid pol} $Mutes {
            if {[$self Secret $jid]} { dict set remote $jid $pol }
        }
        set Applying 1
        dict for {jid pol} $remote {
            $client notify SetBack $jid [dict getdef $pol back ""]
            $client notify set -chat $jid -muted [dict get $pol muted] \
                -mentions [dict get $pol mentions] -quiet [dict getdef $pol quiet 0] \
                -until [dict get $pol until]
        }
        foreach jid [dict keys $Mutes] {
            if {[dict exists $remote $jid]} continue
            set room [string match {*\?join} $jid]
            $client notify set -chat $jid -muted $room -mentions 1 -quiet 0 -until ""
            dict unset Mutes $jid
        }
        set Applying 0
        set Mutes $remote
        $self SaveMutes
        return known
    }

    # -- secret chats (otr.tcl, mtproto.tcl) ---------------------------------
    #
    # A secret chat's mute is this device's
    # alone: kept and applied here like any chat's, never published, and
    # kept through another device's list, which never names one.

    method Secret {jid} {
        expr {[$client privateChat $jid] ne ""}
    }

    # `otr forget`, `mtproto forget`: the chat's mute goes with it.
    method forgetChat {jid} {
        if {[dict exists $Mutes $jid]} {
            dict unset Mutes $jid
            $self SaveMutes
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
