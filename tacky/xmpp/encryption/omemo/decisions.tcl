if 0 {
    tacky_omemo_decisions - what the user decided about devices, synced with
    our other devices: the OMEMO module's part `decisions`.

    One decision a device, {jid device} -> {fp F state S ts T done D at A
    ?blind 1?}, bound to the key it was about: here, in the store (module
    omemo_decision) and as an entry of the sync store's verified tier
    (omemo-trust/JID/DEVICE). The newest stamp wins. What comes from another
    device is put in force only for the key this device itself holds or has
    seen claimed, and waits until then.

    The checks it keeps: a decision for another key does nothing, an
    `accepted` counts for a claimed key alone and is the one way out of
    compromised, a blind trust of a device of our own is not applied, one
    about this device is kept and never tried (TryDecision, TakeDecision);
    an older entry, or one dropped here, does not come back (TakeDecision,
    the stones); a stamp from a clock far ahead falls to the side of doubt
    (LoadDecisions).
}

tacky::type tacky_omemo_decisions {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo
    # The account's store and its id there (module omemo_decision).
    variable store
    variable accountId

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
        set store [$client store]
        set accountId [$client account_id]
    }

    destructor {
        tacky::clock after cancel $DecisionRetryToken
    }

    method DecisionOf {jid dev} {
        $self LoadDecisions
        dict getdef $Decisions [list $jid $dev] {}
    }

    # -- Synced with our other devices: trust decisions ----------------------
    #
    # What the user decided about a device (trusted after checking it;
    # trusted blind, `blind`, after 1.3.10; untrusted; back to undecided, or
    # to trusted blind from verified, undecided marked blind; or a new key
    # accepted) goes to our other devices through the sync store's verified
    # tier (since 1.4.0; sync.tcl, docs/protocol/sync-0.md section 7.4),
    # one entry per device decided about, bound to the key it was about:
    #   omemo-trust/<jid>/<device>  {"fp":F,"state":S,"blind":true}
    # stamped with the decision's own stamp, `blind` only on an undecided
    # (a verification taken back, the key left trusted blind). Here each is
    # a row of omemo_decision: {jid device} -> {fp F state S ts T done D
    # ?blind 1?}. Per
    # device the newest stamp wins. One from elsewhere is applied only to the
    # same key, and only once this device has itself pinned it (trusted,
    # untrusted, undecided) or seen it claimed (accepted), so a synced entry
    # never pins anything (invariant 3); until then it waits (RetryDecisions).
    # A synced `trusted` ends blind trust for the JID, as a verification here
    # does; a synced `blind` makes the device trusted blind, never touching
    # one verified here (TryDecision). A compromised device moves only by an
    # `accepted` for the key it claims. What another device of ours decided
    # about this one is kept, never applied (no device decides its own
    # trust). The tier is read only from this device or one of ours the user
    # verified, so a device the server added cannot decide a key.
    # Until 1.3.10 the decisions went as one list on our private node
    # https://ns.another.im/omemo-trust/0 (seal.tcl, below), merged per
    # device; that node is read once per device to move its list into the
    # store (MoveStart) and never written again.
    variable Decisions {}
    variable DecisionsLoaded 0
    # jid -> Decisions' keys about that JID -> 1, in Decisions' order: a
    # list's arrival judges or retries its JID's decisions without walking
    # every decision ever synced (CompactDecisions, RetryDecisions). Written
    # wherever Decisions is (LoadDecisions, PutDecision, DropDecisions).
    variable DecisionsOf {}

    # {jid dev} -> 1: waiting decisions to try again at idle.
    variable DecisionRetry {}
    variable DecisionRetryToken ""
    # {jid dev} -> the stamp of the decision a compaction dropped: an entry
    # no newer from the node does not bring it back.
    variable DecisionStones {}

    method LoadDecisions {} {
        if {$DecisionsLoaded} return
        set DecisionsLoaded 1
        set Decisions {}
        set DecisionsOf {}
        if {[catch {$store module_prefix $accountId $::xmpp::client::omemo::DECISION_MODULE ""} rows]} return
        set DecisionStones {}
        # A stamp more than the sync store's bound past now (GC_SKEW_US,
        # sync TooFar), kept before 1.4.0 bounded the store's clock, is
        # healed by the decision's direction, so in doubt a refusal stands:
        # one granting trust (trusted, blind, accepted) is stamped 1, which
        # any real decision since outranks; one refusing it (untrusted,
        # undecided) and a stone are stamped now. A decision stamped ahead
        # of now counts as taken now at the latest (`at`, AtmInOrder).
        # Saved so.
        set now [tacky::clock microseconds]
        set most [expr {$now + $::tacky_sync::GC_SKEW_US}]
        set healed {}
        foreach {key value} $rows {
            set d [encoding convertfrom utf-8 $value]
            if {[llength $key] == 3 && [lindex $key 0] eq "gone"} {
                if {[string is entier -strict $d]} {
                    if {$d > $most} {
                        set d $now
                        lappend healed $key $d
                    }
                    dict set DecisionStones [lrange $key 1 2] $d
                }
                continue
            }
            if {[catch {dict get $d ts} ts] || [llength $key] != 2} continue
            if {[string is entier -strict $ts] && $ts > $most} {
                if {[dict getdef $d state ""] in {trusted blind accepted}} {
                    set d [dict replace $d ts 1 at 1]
                    lappend LowerTrust $key
                } else {
                    set d [dict replace $d ts $now at $now]
                }
                lappend healed $key $d
            } elseif {[string is entier -strict $ts] && $ts > $now && ![dict exists $d at]} {
                dict set d at $now
                lappend healed $key $d
            }
            dict set Decisions $key $d
            dict set DecisionsOf [lindex $key 0] $key 1
        }
        foreach {key d} $healed {
            catch {$omemo PutText $::xmpp::client::omemo::DECISION_MODULE $key $d}
        }
        $self LowerTrustEntries
    }

    # The store's entries of granting decisions healed to stamp 1
    # (LoadDecisions): lowered there too, so the store's own heal (which
    # stamps this device's entries now) does not make them outrank a
    # refusal another device made since. Kept until the tier answers.
    variable LowerTrust {}
    method LowerTrustEntries {} {
        if {![llength $LowerTrust] || [catch {$client sync tier verified} T]} return
        foreach k $LowerTrust { catch {$T own_lower [TrustKey {*}$k] 1} }
        set LowerTrust {}
    }

    # A decision kept carries `at`, when it was taken here (this device's
    # clock, microseconds): its stamp, or now when the stamp is later (a
    # clock ahead made it). Never synced; AtmInOrder orders trust messages
    # by it.
    method PutDecision {jid dev d} {
        set k [list $jid $dev]
        set old [dict getdef $Decisions $k {}]
        if {![dict exists $d at] || $old eq "" || [dict get $old ts] != [dict get $d ts]} {
            set now [tacky::clock microseconds]
            set ts [dict get $d ts]
            dict set d at [expr {$ts > $now ? $now : $ts}]
        }
        dict set Decisions $k $d
        dict set DecisionsOf $jid $k 1
        catch {$omemo PutText $::xmpp::client::omemo::DECISION_MODULE $k $d}
        if {[dict exists $DecisionStones $k]} {
            dict unset DecisionStones $k
            catch {$omemo DeleteRows $::xmpp::client::omemo::DECISION_MODULE [list [list gone $jid $dev]]}
        }
    }

    # Whether the decision kept about $jid's device $dev is a verification
    # of the key it holds now.
    method DecidedTrusted {jid dev} {
        set fp [dict getdef [$omemo Row $jid $dev] key ""]
        if {$fp eq ""} { return 0 }
        $self LoadDecisions
        set kept [dict getdef $Decisions [list $jid $dev] {}]
        expr {$kept ne "" && [dict get $kept fp] eq $fp && [dict get $kept state] eq "trusted"}
    }

    # Whether the trust in our own device $dev rests on compared keys for
    # certain: not where it may be a bare tap of before 1.4.0, which counts
    # as trust still. Such a decision went to 1.3.10's list, whose last stamp
    # (TrustSyncTs) every one taken since is past (RecordDecision). One with
    # none on record may be older yet (1.3.10 was the first to keep them), or
    # rests on another client's trust message (XEP-0450), of which nobody
    # knows what the user did there.
    method OwnCompared {dev} {
        set jid [$omemo AccountJid]
        set row [$omemo Row $jid $dev]
        if {$row eq "" || [TrustLevel $row] ne "verified"} { return 0 }
        set d [$self DecisionOf $jid $dev]
        set last [$omemo TrustSyncTs]
        if {$d eq "" || [dict get $d fp] ne [dict get $row key] || [dict get $d state] ne "trusted"} { return 0 }
        expr {[dict get $d ts] > $last}
    }

    # Whether the decision kept about $jid's device $dev is a verification
    # of the key it holds now taken back, the key left trusted blind
    # (undecided marked blind).
    method DecidedTakeBack {jid dev} {
        set fp [dict getdef [$omemo Row $jid $dev] key ""]
        if {$fp eq ""} { return 0 }
        $self LoadDecisions
        set kept [dict getdef $Decisions [list $jid $dev] {}]
        expr {$kept ne "" && [dict get $kept fp] eq $fp && [dict get $kept state] eq "undecided"
            && [dict getdef $kept blind 0]}
    }

    # The user decided $state about $jid's device $dev here: kept, in force,
    # and published. The same decision as the one kept goes up again when
    # the device's row moved ($moved): something changed it since without a
    # decision, and the other devices may hold what the row no longer says.
    # $blind 1 with undecided: a verification taken back while the key
    # stays trusted blind (TakeBackBlind).
    method RecordDecision {jid dev state {moved 0} {blind 0}} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {![$omemo IdentityLoaded] || ($jid eq $accountJid && $dev == $Device)} return
        set fp [dict getdef [$omemo Row $jid $dev] key ""]
        if {$fp eq ""} return
        $self LoadDecisions
        set kept [dict getdef $Decisions [list $jid $dev] {}]
        if {!$moved && $kept ne "" && [dict get $kept fp] eq $fp && [dict get $kept state] eq $state
                && [dict getdef $kept blind 0] == $blind && [dict get $kept done]} return
        # The store's next tick (past the clock and every stamp it has seen,
        # so past what another device decided before this one saw it), the
        # last decision about the device and 1.3.10's last list (TrustSyncTs).
        set ts [tacky::clock microseconds]
        catch { set ts [[$omemo SyncTier] Tick] }
        # Each floor at most as far past now as the store's clock follows
        # (half GC_SKEW_US, sync Saw): a stamp kept from a clock further
        # ahead does not carry this decision there, and the entry takes
        # the decision's own stamp.
        set most [expr {[tacky::clock microseconds] + $::tacky_sync::GC_SKEW_US / 2}]
        set floors [list [dict getdef $kept ts 0] [$omemo TrustSyncTs]]
        foreach floor $floors {
            if {$floor > $most} { set floor $most }
            if {$ts <= $floor} { set ts [expr {$floor + 1}] }
        }
        set d [dict create fp $fp state $state ts $ts done 1]
        if {$blind} { dict set d blind 1 }
        # The same decision again for a row that moved: the store keeps a
        # value it holds at its old stamp, so the entry goes through a
        # tombstone to come back newer, and the other devices apply it again.
        if {$moved} {
            catch {
                set T [$omemo SyncTier]
                set cur [$T own_get [TrustKey $jid $dev]]
                if {$cur ne "" && ![dict get $cur del] && [dict get $cur value] eq [TrustJson $d]} {
                    $T own_delete [TrustKey $jid $dev] $ts
                    dict set d ts [incr ts]
                }
            }
        }
        $self PutDecision $jid $dev $d
        $self SyncDecision $jid $dev $d
    }

    # A decision taken here into the store at its stamp; one the store
    # cannot take stays in force here, and is said.
    method SyncDecision {jid dev d} {
        if {[catch {[$omemo SyncTier] own_set [TrustKey $jid $dev] [TrustJson $d] [dict get $d ts]} err]} {
            jlog inform "OMEMO: the trust decision about $jid/$dev stays on this device, not synced: $err"
        }
    }

    # The store's watcher: another device's decision taken here by the
    # rules below (TakeDecision), its tombstone (a compaction there) drops
    # an older accepted key here too. An entry whose key, fingerprint or
    # state is none of ours is left out; this device's own writes are what
    # it holds already.
    method TrustEntryChanged {key entry remote} {
        if {!$remote || ![$omemo IdentityLoaded]} return
        if {![regexp {^omemo-trust/(.+)/([^/]+)$} $key -> jid dev]} return
        if {[catch {jid norm $jid} bare] || $bare ne $jid || [jid bare $jid] ne $jid} return
        if {![::xmpp::client::omemo::isDeviceId $dev]} return
        set ts [dict get $entry ts]
        $self LoadDecisions
        if {[dict get $entry del]} {
            $self DecisionGone $jid $dev $ts
            return
        }
        if {[catch {::tacky::core::json::parse [dict get $entry value]} v] || [catch {dict size $v}]} return
        set fp [dict getdef $v fp ""]
        set state [dict getdef $v state ""]
        if {![::xmpp::client::omemo::isFingerprint $fp]
                || $state ni $::xmpp::client::omemo::TRUST_STATES} return
        set e [dict create jid $jid device $dev fingerprint $fp state $state ts $ts]
        # `blind` marks a take-back of a verification alone; elsewhere it is
        # left out and the entry read as its state.
        if {$state eq "undecided" && [dict getdef $v blind ""] eq "true"} { dict set e blind 1 }
        $self TakeDecision $e
    }

    # Another device dropped its decision about $jid/$dev (its tombstone
    # stamped $ts): an older accepted key goes here too, leaving its stone;
    # a decision by hand stays (only an accepted key is ever compacted).
    method DecisionGone {jid dev ts} {
        set k [list $jid $dev]
        if {![dict exists $Decisions $k]} return
        set kept [dict get $Decisions $k]
        if {[dict get $kept ts] >= $ts || [dict get $kept state] in {trusted blind untrusted undecided}} return
        $self DropDecisions [list $k] 0
    }

    # Every decision kept, in force or waiting, {jid J device D fingerprint F
    # state S ts T ?blind 1?}: what goes to the node.
    method decisionsSnapshot {} {
        if {![$omemo IdentityLoaded]} { return {} }
        $self LoadDecisions
        set out {}
        foreach k [lsort [dict keys $Decisions]] {
            lassign $k jid dev
            set d [dict get $Decisions $k]
            set e [dict create jid $jid device $dev fingerprint [dict get $d fp] \
                state [dict get $d state] ts [dict get $d ts]]
            if {[dict getdef $d blind 0]} { dict set e blind 1 }
            lappend out $e
        }
        return $out
    }

    # Decisions from another device of ours (checked by the tier or, for
    # 1.3.10's list, by pte_seal): each newer than the one kept for its
    # device replaces it and is tried here, one about this device kept as
    # done and never tried.
    method applyRemoteDecisions {entries} {
        if {![$omemo IdentityLoaded]} { return 0 }
        $self LoadDecisions
        foreach e $entries { $self TakeDecision $e }
        return 0
    }

    # One decision {jid J device D fingerprint F state S ts T ?blind 1?}
    # from another device of ours.
    method TakeDecision {e} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set jid [dict get $e jid]
        set dev [dict get $e device]
        set k [list $jid $dev]
        if {[dict exists $Decisions $k] && [dict get $Decisions $k ts] >= [dict get $e ts]} return
        # Dropped here (a stone no older), or one that would be: not taken
        # back in.
        set d [dict create fp [dict get $e fingerprint] state [dict get $e state] \
            ts [dict get $e ts] done 0]
        if {[dict getdef $e blind 0]} { dict set d blind 1 }
        if {(![dict exists $Decisions $k] && [dict exists $DecisionStones $k]
                && [dict get $DecisionStones $k] >= [dict get $e ts])
                || [$self DecisionDroppable $jid $dev $d]} {
            return
        }
        set own [expr {$jid eq $accountJid && $dev == $Device}]
        $self PutDecision $jid $dev [dict replace $d done $own]
        if {!$own} { $self TryDecision $jid $dev 1 }
    }

    # -- What the list keeps -------------------------------------------------
    #
    # Each decision is kept on every device, so the list would only grow,
    # mostly with devices long gone from their owners' lists, contacts no
    # longer in the roster, or our own pruned ones. A decision the user
    # made by hand -- trusted (verified), blind, untrusted, or
    # undecided (a verification taken back) -- is kept for good; an
    # accepted key only while its device is on one of its owner's lists.
    # The take-back stays because it outranks what another device of ours
    # may still hold: one offline across the compaction keeps the older
    # `trusted`, finds it missing from the node and puts it back up, and a
    # new verified-signer device adopts it -- the device's old key, which a
    # server could re-list, trusted again;
    # the stone against that return is this device's alone. Judged when the owner's lists are all known
    # this connection and one of them changed (ApplyDevicelist; the first
    # answer of a connection counts as a change), and once at the upgrade
    # (CompactDecisionsOnce) for those of JIDs that are no peer at all.
    # What is dropped leaves a stone ({gone J D} -> the dropped stamp), so
    # 1.3.10's list or another device's entry that still carries it does
    # not bring it back unless newer; and its entry in the store becomes a
    # tombstone just past it, which drops it on our other devices too
    # (DecisionGone) unless they hold a newer decision.

    # Whether the decision $d about $jid's device $dev may go.
    method DecisionDroppable {jid dev d} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {[dict get $d state] in {trusted blind untrusted undecided}} { return 0 }
        if {$jid eq $accountJid && $dev == $Device} { return 0 }
        foreach p $::xmpp::client::omemo::PROFILES {
            if {![$omemo ListKnown $jid $p]} { return 0 }
        }
        expr {![llength [$omemo ListedProfiles $jid $dev]]}
    }

    # $jid's decisions that may go, gone.
    method CompactDecisions {jid} {
        if {![$omemo IdentityLoaded]} return
        $self LoadDecisions
        set gone {}
        foreach k [dict keys [dict getdef $DecisionsOf $jid {}]] {
            lassign $k j v
            if {[$self DecisionDroppable $j $v [dict get $Decisions $k]]} { lappend gone $k }
        }
        $self DropDecisions $gone
    }

    # Once, at the first connect of a version that compacts (the mark
    # omemo.trust_compacted, when it ran): what may go of the decisions
    # about JIDs that are no peer at all -- not our own, no roster contact
    # we share presence with, no transport's user, no member of a room we
    # know -- since their lists are never read again to judge them by. Put
    # off while the stored roster is empty (a fresh install, whose roster
    # has not come yet).
    method CompactDecisionsOnce {} {
        set accountJid [$omemo AccountJid]
        if {![$omemo IdentityLoaded] || [$omemo Setting omemo.trust_compacted] ne ""} return
        if {[catch {$client roster get} items] || ![llength $items]} return
        $self LoadDecisions
        set gone {}
        dict for {k d} $Decisions {
            lassign $k j v
            if {[dict get $d state] in {trusted blind untrusted undecided} || $j eq $accountJid} continue
            if {[$omemo DecisionPeer $j]} continue
            lappend gone $k
        }
        $client setting set -key omemo.trust_compacted -value [tacky::clock microseconds]
        $self DropDecisions $gone
    }

    # The decisions $keys gone here, each leaving its stone and, with
    # $synced 1 (a drop of this device's), a tombstone in the store; the
    # count.
    method DropDecisions {keys {synced 1}} {
        if {![llength $keys]} { return 0 }
        set stones {}
        foreach k $keys {
            set ts [dict get $Decisions $k ts]
            if {$synced} {
                catch {[$omemo SyncTier] own_delete [TrustKey {*}$k] [expr {$ts + 1}]}
            }
            dict unset Decisions $k
            set j [lindex $k 0]
            if {[dict exists $DecisionsOf $j $k]} {
                dict unset DecisionsOf $j $k
                if {![dict size [dict get $DecisionsOf $j]]} { dict unset DecisionsOf $j }
            }
            dict unset DecisionRetry $k
            dict set DecisionStones $k $ts
            lappend stones [list gone {*}$k] $ts
        }
        catch {
            $omemo DeleteRows $::xmpp::client::omemo::DECISION_MODULE $keys
            $store commit [lmap {key ts} $stones {
                ::tacky::core::storage::op_module_put_text $accountId \
                    $::xmpp::client::omemo::DECISION_MODULE $key $ts
            }]
        }
        jlog debug "OMEMO trust list: [llength $keys] decision(s) about devices no longer listed dropped,\
            [dict size $Decisions] kept"
        return [llength $keys]
    }

    # The waiting decisions about $jid ($dev, or all of the JID's), tried
    # again at idle, after the message that made a row or changed a key.
    method RetryDecisions {jid {dev ""}} {
        $self LoadDecisions
        foreach k [dict keys [dict getdef $DecisionsOf $jid {}]] {
            if {[dict get $Decisions $k done]} continue
            lassign $k j v
            if {$dev ne "" && $v != $dev} continue
            dict set DecisionRetry $k 1
        }
        if {[dict size $DecisionRetry] && $DecisionRetryToken eq ""} {
            set DecisionRetryToken [tacky::clock after idle [mymethod RunDecisionRetry]]
        }
    }

    method RunDecisionRetry {} {
        set DecisionRetryToken ""
        set due $DecisionRetry
        set DecisionRetry {}
        dict for {k _} $due { $self TryDecision {*}$k }
    }

    # Whether the decision $d from elsewhere, applied to $row, takes a
    # verification back and leaves the key trusted blind: an `undecided`
    # marked blind (the user moved a verified key to "Accepted" there) on a
    # row trusted here. On a row not trusted here it is a plain take-back:
    # never trusted from it, not even blind.
    proc TakeBackBlind {d row} {
        expr {[dict get $d state] eq "undecided" && [dict getdef $d blind 0]
            && [dict get $row trust] eq "trusted"}
    }

    # A decision from elsewhere, put in force when its key is the one this
    # device holds for the device; left waiting otherwise. $arrived: it
    # just came in (TakeDecision), rather than waited for a key: a
    # verification from before the move then leaves the JID's devices in
    # use trusted blind (KeepBlindTrusted).
    method TryDecision {jid dev {arrived 0}} {
        set accountJid [$omemo AccountJid]
        set k [list $jid $dev]
        set d [dict getdef $Decisions $k {}]
        if {$d eq "" || [dict get $d done] || ![$omemo IdentityLoaded]} return
        set row [$omemo Row $jid $dev]
        if {$row eq "" || [dict get $row trust] eq "compromised" && [dict get $d state] ne "accepted"} return
        set fp [dict get $d fp]
        set state [dict get $d state]
        set told 0
        if {$state eq "accepted"} {
            if {[dict get $row key] eq $fp} {
                # Accepted here already, or taken under blind trust.
            } elseif {[dict getdef $row new_key ""] eq $fp} {
                jlog inform "OMEMO $jid/$dev: a new key accepted on another device of ours, accepted here"
                $omemo AcceptKey $jid $dev $fp
            } else {
                return
            }
        } else {
            if {[dict get $row key] ne $fp} return
            set before [dict get $row trust]
            set said ""
            if {$state eq "blind" && $jid eq $accountJid} {
                # A device of our own is trusted only through a comparison
                # (since 1.4.0): a blind trust of one, which a device of
                # 1.3.10 or round one of 1.4.0 could still write, is not
                # applied; it is kept and carried on like any decision.
                jlog inform "OMEMO $jid/$dev: trusted blind on another device of ours, not applied:\
                    our own devices are trusted only by comparing keys"
                $self PutDecision $jid $dev [dict replace $d done 1]
                return
            } elseif {$state eq "blind"} {
                # Trusted blind there: trusted, not verified, here too. One
                # trusted here already stays as it is: a blind trust never
                # takes a verification back (only an undecided marked blind
                # does), and a key verified here stays verified.
                set state trusted
                set new $row
                if {$before ne "trusted"} { set new [dict replace $row trust trusted blind 1] }
                set changed [expr {$new ne $row}]
                set noted blind
                set said "trusted blind"
            } elseif {[TakeBackBlind $d $row]} {
                set state trusted
                set new [dict replace $row blind 1]
                set changed [expr {$new ne $row || [$omemo Verified $jid $dev $fp]}]
                set noted blind
                set said "no longer verified"
            } else {
                set new [dict remove [dict replace $row trust $state] blind kept]
                set changed [expr {$new ne $row || ($state eq "trusted" && ![$omemo Verified $jid $dev $fp])}]
                set noted $state
            }
            if {$changed} {
                if {$arrived && $noted eq "trusted" && [$omemo LegacyTrust $d]} {
                    $omemo KeepBlindTrusted $jid $dev
                }
                $omemo PutRow $jid $dev $new
                $omemo NoteVerified $jid $dev $noted
                jlog inform "OMEMO $jid/$dev: [expr {$said ne "" ? $said : $state}]\
                    on another device of ours, here too"
                if {$before ne $state} {
                    $client emit omemo <TrustChanged> -jid $jid -device $dev -state $state
                }
                $omemo EmitTrustList $jid
                set told 1
            }
        }
        $self PutDecision $jid $dev [dict replace $d done 1]
        # Our own device, trusted here already by less than a comparison (a
        # trust message): what asks for one hears that there was one now.
        if {!$told && $jid eq $accountJid && [$self OwnCompared $dev]} {
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state trusted
            $omemo EmitTrustList $jid
        }
    }
    # Every decision, {jid device} -> it, in force or waiting.
    method AllDecisions {} {
        $self LoadDecisions
        return $Decisions
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_decisions { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
