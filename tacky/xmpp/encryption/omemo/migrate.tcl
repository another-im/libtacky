if 0 {
    tacky_omemo_migrate - what an account from before 1.4.0 needs once: the
    OMEMO module's part `migrate`. When the owner says that nobody comes from
    there any more, this file goes, with the lines that call it.

      1.3.10's two lists on private nodes, chats' choices and trust
      decisions, read once and moved into the sync store (declare, MoveStart,
      MoveDone; docs/protocol/sync-0.md section 7.5)
      the blind trusts 1.3.10 never recorded (CarryBlind), and a contact's
      devices in use kept when an old verification comes (KeepBlindTrusted)
      rows keyed by a JID's wire spelling (MergedRow, MigrateSpellings)
      what rooms said of themselves, once kept here, handed to muc
      (HandOverRoomMemory)

    The check it keeps: the old nodes are read as signed by a device of ours
    the user verified, and no other (DeclareOld).
}

tacky::type tacky_omemo_migrate {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo
    # The account's store and its id there.
    variable store
    variable accountId

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
        set store [$client store]
        set accountId [$client account_id]
    }

    # Of two rows for one device under two spellings of its JID, the one to
    # keep: the older pin (first_seen, the one that was there first), the
    # other's key as new_key when it is another; a decided trust (anything
    # but undecided) wins over an undecided one of the same age.
    method MergedRow {a b} {
        set fa [dict getdef $a first_seen 0]
        set fb [dict getdef $b first_seen 0]
        if {$fb != 0 && ($fa == 0 || $fb < $fa)} { lassign [list $b $a] a b }
        if {[dict getdef $a trust ""] eq "undecided" && [dict getdef $b trust ""] ni {"" undecided}
                && [dict getdef $a key ""] eq [dict getdef $b key ""]} {
            dict set a trust [dict get $b trust]
        }
        if {[dict getdef $b key ""] ne "" && [dict getdef $b key ""] ne [dict getdef $a key ""]
                && [dict getdef $a new_key ""] eq ""} {
            dict set a new_key [dict get $b key]
        }
        return $a
    }

    # The device/, session/ and pending/ rows of the devices in $moved
    # ({old norm dev} each) written under the prepared JID and the old
    # spelling's deleted, in one commit; a session already under the
    # prepared key stays and the old one goes.
    method MigrateSpellings {moved} {
        set m $::xmpp::client::omemo::MODULE
        set ops {}
        set sessions [$store module_prefix $accountId $m session/]
        set pendings [$store module_prefix $accountId $m pending/]
        foreach entry $moved {
            lassign $entry old norm dev
            # LoadDevices has put the row under $norm already.
            lappend ops [::tacky::core::storage::op_module_delete $accountId $m device/$old/$dev]
            lappend ops [::tacky::core::storage::op_module_put_text $accountId $m device/$norm/$dev \
                [$omemo Row $norm $dev]]
            foreach p $::xmpp::client::omemo::PROFILES {
                set from session/$p/$old/$dev
                set to session/$p/$norm/$dev
                if {![dict exists $sessions $from]} continue
                lappend ops [::tacky::core::storage::op_module_delete $accountId $m $from]
                if {![dict exists $sessions $to]} {
                    lappend ops [::tacky::core::storage::op_module_put $accountId $m $to [dict get $sessions $from]]
                }
            }
            if {[dict exists $pendings pending/$old/$dev]} {
                lappend ops [::tacky::core::storage::op_module_delete $accountId $m pending/$old/$dev]
                if {![dict exists $pendings pending/$norm/$dev]} {
                    lappend ops [::tacky::core::storage::op_module_put_text $accountId $m pending/$norm/$dev \
                        [encoding convertfrom utf-8 [dict get $pendings pending/$old/$dev]]]
                }
            }
        }
        if {[catch {$store commit $ops} err]} {
            jlog warn "OMEMO: rows under an unprepared JID spelling could not be re-keyed: $err"
            return
        }
        jlog inform "OMEMO: [llength $moved] device row(s) re-keyed under the prepared JID"
    }

    # What rooms said they are was this module's to keep before it was
    # muc's (omemo_muc eligible/<room>: "ok", or the reasons it could not use
    # OMEMO): handed to muc once, for a room muc has not seen itself, and
    # dropped, so a private room is still known before its next join.
    method HandOverRoomMemory {} {
        if {[catch {$store module_prefix $accountId \
                $::xmpp::client::omemo::MUC_MODULE eligible/} rows]} return
        set gone {}
        foreach {key raw} $rows {
            lappend gone $key
            set room [string range $key [string length eligible/] end]
            if {[catch {jid norm $room} room]} continue
            # A client with no muc (a test's) keeps them.
            if {[catch {$client muc PrivacyOf $room 1} kept]} return
            if {[dict get $kept known]} continue
            set value [encoding convertfrom utf-8 $raw]
            set features {}
            if {$value eq "ok" || "not_members_only" ni $value} {
                lappend features muc_membersonly
            }
            if {$value eq "ok" || "anonymous" ni $value} {
                lappend features muc_nonanonymous
            }
            catch {$client muc KeepFeatures $room $features}
        }
        $omemo DeleteRows $::xmpp::client::omemo::MUC_MODULE $gone
    }

    # -- the old node, read once (1.3.10's list) --

    # A newer list from the node (checked by pte_seal under 1.3.10's rules):
    # each entry {jid J enabled 0|1|"" mode M}, one whose jid is no chat's
    # bare JID, whose enabled is no 0 or 1 or whose mode is no mode left out,
    # a repeated JID kept once (its first); an error for XML that is no such
    # list.
    method ApplyChatsItem {ts xml from} {
        set ns $::xmpp::client::omemo::NS_CHATS
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "chats" || [dict get $node ns] ne $ns} {
            error "not a list of $ns"
        }
        set entries {}
        set seen {}
        xsearch $node chat -script chatNode {
            set jid [xsearch $chatNode -get @jid]
            set en [xsearch $chatNode -get @enabled]
            set mode [xsearch $chatNode -get @mode]
            if {$mode eq ""} { set mode auto }
            if {[string match {*\?join} $jid] || ![::tacky_chatsync::IsChatJid $jid]} continue
            if {$en ni {"" 0 1} || ![dict exists $::xmpp::client::omemo::MODES $mode]
                    || [dict exists $seen $jid]} continue
            dict set seen $jid 1
            lappend entries [dict create jid $jid enabled $en mode $mode]
        }
        $self applyRemoteChats $ts $entries
    }

    # The old list's stamp here (1.3.10's omemo.chats_ts), 0 for none.
    method chatsTs {} { $self StampSetting omemo.chats_ts }

    # A list stamp kept in setting $key, 0 for none; one too far ahead (kept
    # before 1.4.0 bounded them) is 1, and saved so (pte_seal healed).
    method StampSetting {key} {
        set v [$omemo Setting $key]
        if {![string is entier -strict $v]} { return 0 }
        set h [::xmpp::client::pte_seal::healed $v]
        if {$h != $v} { catch {$client setting set -key $key -value $h} }
        return $h
    }

    # {ts entries}: every chat with an explicit choice, by JID, each {jid J
    # enabled 0|1|"" mode auto|legacy|modern} ("" for no switch).
    method chatsSnapshot {} {
        set chats {}
        foreach key [$client setting list] {
            if {![regexp {^omemo\.(enabled|mode)\.(.+)$} $key -> kind jid]} continue
            set v [$client setting get -key $key]
            if {$kind eq "enabled"} {
                if {$v eq ""} continue
                dict set chats $jid enabled [expr {!![string is true -strict $v]}]
            } elseif {[dict exists $::xmpp::client::omemo::MODES $v] && $v ne "auto"} {
                dict set chats $jid mode $v
            }
        }
        set out {}
        foreach jid [lsort [dict keys $chats]] {
            lappend out [dict create jid $jid enabled [dict getdef $chats $jid enabled ""] \
                mode [dict getdef $chats $jid mode auto]]
        }
        list [$self chatsTs] $out
    }

    # The old node's newer list: it replaces the choices here whole, a chat
    # it does not list back to the default, as 1.3.10 applied it (what the
    # store holds newer is applied over it right after, MoveChats). The
    # hosts hear what moved.
    method applyRemoteChats {ts entries} {
        set want {}
        foreach e $entries { dict set want [dict get $e jid] $e }
        set before [lindex [$self chatsSnapshot] 1]
        set had {}
        foreach e $before { dict set had [dict get $e jid] $e }
        set touched {}
        dict for {jid e} $had {
            if {![dict exists $want $jid]} { lappend touched $jid }
        }
        dict for {jid e} $want {
            if {[dict getdef $had $jid ""] ne $e} { lappend touched $jid }
        }
        foreach jid $touched {
            set e [dict getdef $want $jid {enabled "" mode auto}]
            set en [dict get $e enabled]
            set mode [dict get $e mode]
            $client setting set -key omemo.enabled.$jid -value $en
            $client setting set -key omemo.mode.$jid -value [expr {$mode eq "auto" ? "" : $mode}]
        }
        $client setting set -key omemo.chats_ts -value $ts
        foreach jid $touched { $omemo ChatChoiceTold $jid }
        return $touched
    }

    # The move of the list here into the store (docs/protocol/sync-0.md
    # section 7.5): every choice put at the list's stamp (the clock's when
    # it has none), puts only; then every entry the store holds applied
    # here, so what another device wrote since wins over the old list.
    method MoveChats {T} {
        lassign [$self chatsSnapshot] ts entries
        foreach e $entries {
            set jid [dict get $e jid]
            set at [expr {$ts > 0 ? [list $ts] : {}}]
            if {[catch {$T own_set omemo-chat/$jid [ChatJson [dict get $e enabled] [dict get $e mode]] {*}$at} err]} {
                jlog inform "OMEMO: the choice for $jid was not moved into the sync store: $err"
            }
        }
        foreach {key entry} [$T own_list omemo-chat/ -deleted 1] { $omemo ApplyChatEntry $key $entry }
    }

    # The move of the decisions kept here into the store: each at its own
    # stamp, waiting or in force, puts only; then every entry the store
    # holds taken as another device's would be (newer per device wins).
    method MoveTrust {T} {
        $omemo LoadDecisions
        $self CarryBlind
        $client setting set -key omemo.trust_blind_carried -value 1
        dict for {k d} [$omemo AllDecisions] {
            if {[catch {$T own_set [TrustKey {*}$k] [TrustJson $d] [dict get $d ts]} err]} {
                jlog inform "OMEMO: the trust decision about [join $k /] was not moved into the sync store: $err"
            }
        }
        foreach {key entry} [$T own_list omemo-trust/ -deleted 1] { $omemo TrustEntryChanged $key $entry 1 }
    }

    # What 1.3.10 never recorded, made decisions for the move (since 1.4.0,
    # after beta1): until 1.3.10 a blind trust by hand (`omemo trust -blind
    # 1`, the prompt's "Blind trust", a row trusted and blind) recorded
    # nothing unless it took a verification back, so a list moved as it
    # stood carried a contact's verification without the blind trusts of
    # their other devices, and another device of ours, where those were
    # only undecided under the setting, stopped encrypting to them when
    # the verification came. Each row of a contact trusted blind here goes
    # as `blind`: at stamp 1 when no decision is kept about its device (when
    # it was trusted is not known, so any decision by hand outranks it),
    # else just past the decision in force that the row left behind (a
    # refusal or a take-back before the tap, an accepted or an older key);
    # a `trusted` kept for the row's key (a verification moved to blind
    # trust before 1.2.5, which recorded nothing) goes as the verification
    # taken back (undecided marked blind). A decision still waiting, a
    # device of our own (never trusted blind from an entry), a row without
    # a key and one KeepBlindTrusted made (the row's `kept`: no word of
    # the user's) are left alone. The keys of the decisions made.
    method CarryBlind {} {
        set accountJid [$omemo AccountJid]
        if {![$omemo IdentityLoaded]} { return {} }
        $omemo LoadDecisions
        set out {}
        dict for {jid rows} [$omemo AllRows] {
            if {$jid eq $accountJid} continue
            dict for {dev row} $rows {
                if {[dict get $row trust] ne "trusted" || ![dict getdef $row blind 0]
                        || [dict getdef $row kept 0]} continue
                set fp [dict getdef $row key ""]
                if {![::xmpp::client::omemo::isFingerprint $fp]} continue
                set k [list $jid $dev]
                set kept [$omemo DecisionOf {*}$k]
                set d [dict create fp $fp state blind ts 1 done 1]
                if {$kept ne ""} {
                    if {![dict get $kept done]} continue
                    set ks [dict get $kept state]
                    if {[dict get $kept fp] eq $fp} {
                        if {$ks eq "blind" || ($ks eq "undecided" && [dict getdef $kept blind 0])} continue
                        if {$ks eq "trusted"} { set d [dict replace $d state undecided blind 1] }
                    }
                    dict set d ts [expr {[dict get $kept ts] + 1}]
                }
                $omemo PutDecision $jid $dev $d
                lappend out $k
            }
        }
        if {[llength $out]} {
            jlog inform "OMEMO: [llength $out] blind trust(s) taken before 1.4.0 go to our other devices"
        }
        return $out
    }

    # The same on a device that moved its decisions before this was done
    # (1.4.0-beta1), once (omemo.trust_blind_carried), at a settle of the
    # verified tier: each such decision into the store, where a device of
    # ours that lost a contact's devices to the moved verification takes
    # them back as trusted blind.
    method CarryBlindOnce {} {
        if {![$omemo IdentityLoaded] || [$omemo Setting omemo.trust_blind_carried] eq "1"} return
        # CarryBlind names only what it has just decided.
        foreach k [$self CarryBlind] { $omemo SyncDecision {*}$k [$omemo DecisionOf {*}$k] }
        $client setting set -key omemo.trust_blind_carried -value 1
    }

    # When this device moved its decisions (omemo.trust_moved_at,
    # microseconds; on one that moved under 1.4.0-beta1, the first settle
    # of a later version): "" while it has not. A verification stamped
    # before it was taken before this device read the store (LegacyTrust).
    method TrustMovedAt {} {
        set v [$omemo Setting omemo.trust_moved_at]
        expr {[string is entier -strict $v] ? $v : ""}
    }

    # Whether the decision $d, just in from another device of ours, is from
    # before this device moved: one this device never applied while it ran
    # 1.3.10 (whose signer rule left out an own device trusted by a bare
    # tap) or that the other device moved after.
    method LegacyTrust {d} {
        set at [$self TrustMovedAt]
        expr {$at eq "" || [dict get $d ts] < $at}
    }

    # A verification of $jid's device $dev from before the move is about to
    # end blind trust for $jid here: the JID's other devices this device
    # encrypts to under the setting alone (undecided, their key pinned)
    # stay as they are used, trusted blind, rather than drop out of every
    # send with nobody asked; 1.3.10's list could not say whether the
    # device that verified trusted them blind (CarryBlind). Local: no
    # decision is recorded, and the row is marked `kept` (until the user
    # next decides about it) so the move does not carry it to our other
    # devices as a blind trust by hand. A device that shows up after is asked about as
    # ever, and a verification taken since the move ends blind trust as
    # it always did.
    method KeepBlindTrusted {jid dev} {
        set accountJid [$omemo AccountJid]
        if {$jid eq $accountJid || ![$omemo blind_trust] || [$omemo AnyVerified $jid]} return
        dict for {v row} [$omemo RowsOf $jid] {
            if {$v == $dev || [dict get $row trust] ne "undecided" || [dict getdef $row key ""] eq ""} continue
            $omemo PutRow $jid $v [dict replace $row trust trusted blind 1 kept 1]
            $omemo NoteVerified $jid $v blind
            jlog inform "OMEMO $jid/$v: stays trusted blind, a verification of $jid/$dev\
                from before 1.4.0 came from another device of ours"
            $client emit omemo <TrustChanged> -jid $jid -device $v -state trusted
        }
    }

    # -- The move into the sync store (docs/protocol/sync-0.md section 7.5) --
    #
    # Once per device and type (omemo-chats, omemo-trust), at the first
    # sync:<Settled> of the verified tier with a session up: a device that
    # held the list before (HeldBefore: a stamp or an element), or one whose
    # tier holds no moved/<type> yet, reads the old node once under 1.3.10's
    # rules (pte_seal want, then the list's -settled: MoveDone); a fresh
    # device on an account moved already skips it, the old node being stale
    # by then. MoveDone puts every element held here into the store at its
    # own stamp (puts only), applies what the store holds newer, writes
    # moved/<type> and marks the device (sync_moved:<type>), and retires the
    # old list: it is not read again nor written, and is deleted
    # (sync.tcl OldRun). Without an OMEMO identity the store is local
    # and a list held here moves without the old node (one that holds none
    # waits for the identity). A store too full for the marker leaves the
    # move to be tried at the next session.

    # type -> 1 while this session's read of the old node is out.
    variable Moving {}
    # type -> 1 when this device held the type's list before the upgrade
    # (made in the constructor, before the store changes anything here).
    variable HeldBefore {}

    # Whether this device holds the type's list (a stamp or an element).
    method HeldHere {type} {
        switch -- $type {
            omemo-chats {
                expr {[$self chatsTs] > 0 || [llength [lindex [$self chatsSnapshot] 1]]}
            }
            omemo-trust {
                # The store's rows, not loaded here (LoadDecisions is lazy).
                expr {[$self TrustSyncTs] > 0
                    || (![catch {$store module_prefix $accountId $::xmpp::client::omemo::DECISION_MODULE ""} rows]
                        && [llength $rows])}
            }
        }
    }

    # The type's old node, kept to be read once (pte_seal's -legacy list).
    method DeclareOld {type} {
        switch -- $type {
            omemo-chats {
                $client pte_seal sync omemo-chats -node $::xmpp::client::omemo::NS_CHATS -legacy 1 \
                    -what "OMEMO chat choices" -list "an OMEMO chat list" -signer verified \
                    -stamp [mymethod chatsTs] -apply [mymethod ApplyChatsItem] \
                    -settled [mymethod MoveDone omemo-chats] -unread [mymethod MoveUnread omemo-chats]
            }
            omemo-trust {
                $client pte_seal sync omemo-trust -node $::xmpp::client::omemo::NS_TRUST -legacy 1 \
                    -what "OMEMO trust decisions" -list "an OMEMO trust list" -signer verified \
                    -stamp [mymethod TrustSyncTs] -apply [mymethod ApplyDecisionsItem] \
                    -settled [mymethod MoveDone omemo-trust] -unread [mymethod MoveUnread omemo-trust]
            }
        }
    }

    method MoveStart {type state} {
        if {[MovedHere $client $type]} {
            catch {$client pte_seal retire $type}
            if {$type eq "omemo-trust" && $state eq "ready"} {
                # Moved under 1.4.0-beta1: the stamp it did not keep, and
                # the blind trusts it did not carry.
                if {[$self TrustMovedAt] eq ""} {
                    $client setting set -key omemo.trust_moved_at -value [tacky::clock microseconds]
                }
                $self CarryBlindOnce
            }
            return
        }
        if {[dict exists $Moving $type]} return
        set held [dict getdef $HeldBefore $type 0]
        # No identity yet (a fresh install makes one at its first session):
        # nothing here to move, and the old node waits for the identity.
        if {$state ne "ready" && !$held} return
        dict set Moving $type 1
        if {$state ne "ready" || !($held || ![$client sync was_moved verified $type])} {
            $self MoveDone $type
            return
        }
        jlog debug "OMEMO: $type moves into the sync store: its old node is read once"
        if {[catch {$client pte_seal want $type}]} {
            $self MoveDone $type
        } elseif {![$client pte_seal settling $type]} {
            # Read this session already, and not moved since the store had
            # no room (MoveDone): the next session's.
            dict unset Moving $type
        }
    }

    # The old node's read failed (a timeout, the stream gone, an error
    # other than item-not-found): nothing moves, nothing is marked, and the
    # node is read again at a later read of the tier, the next session's at
    # the latest (sync-0.md 7.5); the pulls held for it are told.
    method MoveUnread {type} {
        if {![dict exists $Moving $type]} return
        dict unset Moving $type
        jlog inform "OMEMO: the old $type list was not read; moved at the next session"
        if {$type eq "omemo-trust"} { $omemo ReleasePulls }
    }

    # The old node read (or skipped): the list here moved into the store.
    method MoveDone {type} {
        if {![dict exists $Moving $type]} return
        dict unset Moving $type
        if {[catch {$omemo SyncTier} T]} return
        switch -- $type {
            omemo-chats { $self MoveChats $T }
            omemo-trust {
                $self MoveTrust $T
                $omemo ReleasePulls
            }
        }
        if {[catch {$client sync mark_moved verified $type} err]} {
            jlog inform "OMEMO: $type not marked moved, tried again next session: $err"
            return
        }
        catch {$client pte_seal retire $type}
        if {$type eq "omemo-trust" && [$self TrustMovedAt] eq ""} {
            $client setting set -key omemo.trust_moved_at -value [tacky::clock microseconds]
        }
        jlog debug "OMEMO: $type moved into the sync store"
    }

    # The newest stamp of 1.3.10's list this device applied or published.
    method TrustSyncTs {} { $self StampSetting omemo.trust_sync_ts }

    # A newer list from the node: entries {jid J device D fingerprint F
    # state S ts T}, one whose jid is no bare JID, whose id is no device id,
    # whose fp is no hex key, whose state is none of ours or whose ts is no
    # positive integer left out, of two for one device the newer; merged
    # here (applyRemoteDecisions); an error for XML that is no such list.
    # 1.3.10's list, read once (MoveStart).
    method ApplyDecisionsItem {ts xml from} {
        set ns $::xmpp::client::omemo::NS_TRUST
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "decisions" || [dict get $node ns] ne $ns} {
            error "not a list of $ns"
        }
        set out {}
        xsearch $node device -script d {
            set jid [xsearch $d -get @jid]
            set dev [xsearch $d -get @id]
            set fp [xsearch $d -get @fp]
            set state [xsearch $d -get @state]
            set t [xsearch $d -get @ts]
            if {[catch {jid norm $jid} bare] || $bare ne $jid || [jid bare $jid] ne $jid} continue
            if {![::xmpp::client::omemo::isDeviceId $dev]} continue
            if {![::xmpp::client::omemo::isFingerprint $fp]
                    || $state ni $::xmpp::client::omemo::TRUST_STATES} continue
            if {![string is entier -strict $t] || $t <= 0} continue
            set k [list $jid $dev]
            if {[dict exists $out $k] && [dict get $out $k ts] >= $t} continue
            dict set out $k [dict create jid $jid device $dev fingerprint $fp state $state ts $t]
            # blind='1' marks a take-back of a verification alone; elsewhere
            # it is left out and the entry read as its state.
            if {$state eq "undecided" && [xsearch $d -get @blind] eq "1"} {
                dict set out $k blind 1
            }
        }
        $client setting set -key omemo.trust_sync_ts -value $ts
        $omemo applyRemoteDecisions [dict values $out]
    }
    # Which old lists this device held before the store changes anything
    # here, and their nodes kept to be read once (the module's constructor).
    method declare {} {
        foreach type {omemo-chats omemo-trust} {
            if {[MovedHere $client $type]} continue
            dict set HeldBefore $type [$self HeldHere $type]
            catch {$self DeclareOld $type}
        }
    }
    # A new session: a move's read of the last one was dropped with it.
    method ready {} { set Moving {} }
    # Whether a move of TYPE is out, reading its old node.
    method moving {type} { dict exists $Moving $type }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_migrate { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
