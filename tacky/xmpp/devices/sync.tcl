# tacky_sync - the account's sync store (https://ns.another.im/sync/0,
# docs/protocol/sync-0.md): key/value entries for the account's own
# devices, sealed to them under https://ns.another.im/sealed/1
# (seal.tcl) and merged per key. libtacky never reads a host's value.
#
# One store type, three tiers, each a node of its own with the same format
# and its own limits (Limits: the open tier's are larger since 1.4.0):
#
#   tier      node                                   signer    recipients
#   open      https://ns.another.im/sync/0           usable    usable
#   verified  https://ns.another.im/sync/0#verified  verified  usable
#   secret    https://ns.another.im/sync/0#secret    compared  compared
#
# "usable": a device of ours OMEMO would encrypt to; "verified": this
# device or one of ours the user verified; "compared": this device or one
# of ours whose codes were compared for certain, not one that may have been
# trusted by a tap before 1.4.0 (pte_seal OwnDeviceMeets; since 1.5.0, the
# secret tier was `verified` before). The open tier is the store of 1.3.10 (module store
# `sync`, the hosts' entries); the verified (`sync.v`) and secret
# (`sync.s`) tiers hold libtacky's own entries alone. The seal context is
# {node itemId}, so an item of one tier never opens in another. Each node
# is declared resealable with its rules and in caps with +notify.
#
# An entry is (ns, key) -> value with a stamp `ts` on a hybrid logical
# clock (microseconds: a write takes max(now, newest seen + 1)), its
# writer's OMEMO device id `dev` breaking a tie, and `del` for a tombstone.
# The newer (ts, dev) wins, a tombstone like any write. Entries are spread
# over 64 buckets by the first byte of SHA-256(ns 0x00 key) modulo 64, one
# item each (b00..b3f); item `head` lists each bucket's last write and the
# SHA-256 of its plaintext, so a connect reads the head and then only the
# buckets that changed (at most 8 per request, or the whole node when more
# did and one answer holds it: OneAnswer). A resumed stream reads
# nothing, PEP events bring each change, unless the stream went down while
# the connect's read was on its way: its answers are dropped, so the
# resume reads the store again.
#
#   <bucket xmlns='https://ns.another.im/sync/0' id='b1c' gc='TS'>
#     <e space='NS' k='KEY' ts='TS' dev='DEV' ?del='1'?>VALUE</e> ...
#   </bucket>
#   <head xmlns='https://ns.another.im/sync/0' buckets='64'>
#     <b id='b1c' ts='TS' dev='DEV' sha='B64' size='N'/> ...
#   </head>
#
# Writes are kept here at once (the tier's module state) and published
# after PUBLISH_MS, a burst to one bucket as one publish: the bucket, then
# once the server took it the head. A bucket from the node is merged entry
# by entry; when this device then holds something the node's copy lacks it
# publishes the merged bucket after a random MERGE_JITTER_MS, which two
# devices writing one bucket at once converge through. Tombstones are
# dropped from a bucket 90 days (GC_US) before its newest entry or now,
# whichever is earlier, the bucket's `gc` saying up to where; an entry
# here older than a bucket's gc and absent from it is dropped (and told
# deleted), unless it was written here and never went up or the bucket's
# item is no newer than the one that brought it here (Forgets); an entry
# of a copy whose gc is behind ours and sealed before ours moved, below
# ours and unknown here, is not taken (Stale), and an emptied bucket keeps
# its gc. A gc later than
# now less GC_US, give or take GC_SKEW_US (a device whose clock is far
# ahead wrote it), is taken as that bound. A copy this device published
# over an item of the bucket it could not read (below) is not compacted
# and carries no gc for GC_US after (since 1.4.0). A publish the server
# refuses for a reason that may pass (a wait, a timeout, an internal
# error) is tried again after RETRY_FIRST_MS, doubling up to
# RETRY_MAX_MS.
#
# An item this device cannot open: not sealed to it, or signed by a
# device of ours whose key is not in yet (UNREADABLE), holds this device's
# changes to it back for UNREAD_GRACE_MS. On the verified and secret tiers
# an item signed by a device of ours the user has not verified here (on the
# secret tier: not compared; UNVERIFIED), and on every tier one pte_seal refuses (REFUSED: signed by a
# device of ours that is not trusted here -- any not verified, once one is --
# or by none of ours, or with no good signature; since 1.5.0), is never merged
# and counts as absent: at the read of a session (<Ready>, not a re-read,
# never a PEP event) a bucket of it this device holds entries for goes up
# over it at once, and such a head is read past (every bucket) and replaced.
# So does the re-read after the user verified one more of our devices: what
# goes up then is sealed to it. Either kind is read again when our own
# devices' trust changes (omemo <TrustList> for our JID).
#
# Tacky API (the open tier; the schema's module sync):
#   tacky sync set -acc A -ns NS -key K -value V ?-seen TS? ?-seen_dev DEV?
#                                    -> SyncEntry (-seen, here and in delete,
#                                    since 1.5-rc3: nothing written over a
#                                    newer one, Unseen)
#   tacky sync get -acc A -ns NS -key K            -> SyncEntry
#   tacky sync delete -acc A -ns NS -key K ?-seen TS? ?-seen_dev DEV? -> SyncEntry
#   tacky sync list -acc A -ns NS ?-prefix P? ?-after K? ?-max N? ?-deleted B?
#       -> {entries {SyncEntry ...} more B last K}
#   tacky sync status -acc A                       -> SyncStatus
#   events <Changed> <Synced> <Failed>
#
# The namespace `tacky` is refused to hosts and is libtacky's own: its
# entries are kept, merged and published like any other, never told to a
# host (no <Changed>); their owners hear of them through `watch`.
#
# Internal, for libtacky's owners of a type (no schema change; the key's
# first segment names the type, docs/protocol/sync-0.md section 7.4):
#   $client sync tier open|verified|secret -> T, the tier's store
#   $T own_set KEY VALUE ?TS?   -> 1 when it changed something here; TS
#       (microseconds) defaults to the clock's next tick, the newer (ts, dev)
#       wins as from a device; writing the value the key holds is a no-op
#   $T own_delete KEY ?TS?      -> 1 when it changed something (a tombstone)
#   $T own_get KEY              -> {value V ts T dev D del 0|1} or ""
#   $T own_list PREFIX ?-deleted 1? -> {KEY ENTRY ...} sorted by key
#   $T watch PREFIX CMD         -> {*}CMD KEY ENTRY REMOTE on every change of
#       a key under PREFIX: REMOTE 0 for this device's own_set/own_delete, 1
#       for one merged from the node (an entry the gc horizon dropped comes
#       as del 1); an error in CMD is logged, never raised to the store
#   $T unwatch CMD              CMD watches no more
#   $T ready                    -> 1 once this session's read is in (or the
#       store is local: no OMEMO identity, no PEP)
#   $T blocked KEY ?UNVERIFIED? -> 1 when the read left KEY's bucket unknown
#       here (not openable, UNREADABLE or UNVERIFIED, or its fetch failed):
#       the node may hold an entry this device has not seen; one refused
#       counts as UNVERIFIED while its signer is on our device list, and as
#       nothing there once it is not; UNVERIFIED 0 leaves these out
#   $T failed                   -> 1 when the read got an error other than
#       item-not-found (the store is ready all the same, as an empty node)
#   bus sync:<Settled> -tier NAME -state ready|local
#       once a session's read of the tier is in, and on a resume
#   own_set/own_delete raise {TACKY SYNC FULL} when the node would pass its
#   limits, {TACKY SYNC BAD_KEY|BAD_VALUE} for what the store cannot carry;
#   an owner catches it, logs, and keeps its local state.
#
# The move of an old list (docs/protocol/sync-0.md section 7.5), shared
# by every owner:
#   $client sync moved TYPE           -> 1 when this device moved TYPE already
#                                        (account setting sync_moved:TYPE)
#   $client sync was_moved TIER TYPE  -> 1 when the tier holds moved/TYPE
#   $client sync old_read NODE TOOK   the old node NODE was read here: TOOK 1
#                                        when its list opened or it held none,
#                                        0 when it holds one this device could
#                                        not open or take
#   $client sync mark_moved TIER TYPE  the device marked; moved/TYPE `{}`,
#                                        when absent and the old node was read
#                                        (old_read), is written to the tier
#                                        once all put there is on the server
#                                        (OldRun); an error, nothing marked,
#                                        when the store refused an element of
#                                        the type (FULL)
#
# The old node of each moved type (OLD_NODES) is deleted, an owner
# <delete/> on the account's PEP service (since 1.4.0), and only when
# nothing can be lost by it (OldRun): this device has moved the type
# (sync_moved:TYPE); it read the old node itself (sync_old_read:TYPE 1), or
# never had to, the tier holding moved/TYPE, which a device that read it
# wrote; and all it put into the tier is on the node, the head too. So a
# node this device could not open (sync_old_read:TYPE 0) stays, for the
# device that can. For the first time that is
# tried at the mark or at a later session's sync:<Settled> -state ready of
# the type's tier: item-not-found, feature-not-implemented and
# service-unavailable count as gone; another refusal is tried again at the
# next session, and after a second one left; an answer of type `wait` (a
# timeout) is tried again at the next session without counting. Done (or
# left) is the account setting sync_old_deleted:TYPE 1, a counted refusal 0
# before it.
#
# A device of 1.3 puts its nodes back (it publishes its own copy when it
# finds none). Since 1.5.0, which supports no 1.3 device beside it, they go
# again: once a session the account's PEP nodes are listed (disco#items,
# OldSweep) and each old node there is deleted as above, unread -- it holds
# that device's own list, which the device keeps and brings into the store
# itself when it updates. One attempt a session per node, whatever comes.
#
# mute/0 is not deleted: its item is retracted (OLD_RETRACT). A 1.3 device
# with no OMEMO identity takes a <delete/> event of that node, or a
# <purge/>, for an emptied list and unmutes every chat; it reads nothing in
# a retraction. The other lists' 1.3 readers ignore both. The empty node
# stays listed, so a sweep first asks whether it holds an item.
#
# An owner, in short (a type `ex` on the verified tier, its old node
# https://ns.another.im/ex/0):
#
#   # a local change mirrored into the store
#   proc ExSet {client chat json} {
#       set T [$client sync tier verified]
#       if {[catch {$T own_set ex/$chat $json} err]} {
#           jlog inform "ex: not synced: $err"
#       }
#   }
#   # the store's changes applied here (the owner's own rules per element)
#   [$client sync tier verified] watch ex/ [list ExApply $client]
#   proc ExApply {client key entry remote} {
#       if {!$remote} return
#       set chat [string range $key 3 end]
#       if {[dict get $entry del]} { ExForget $chat } else { ExTake $chat [dict get $entry value] }
#   }
#   # the old node, kept read-only for the move
#   $client pte_seal sync ex -node https://ns.another.im/ex/0 -legacy 1 \
#       -signer verified -stamp ExStamp -snapshot ExSnapshot -apply ExApplyOld \
#       -what "ex entries" -list "an ex list" -settled [list ExOldRead $client]
#   # once the tier's read is in: decide, then read the old node once
#   $client bus subscribe $tag sync:<Settled> [list ExSettled $client]
#   proc ExSettled {client args} {
#       if {[dict get $args -tier] ne "verified" || [dict get $args -state] ne "ready"} return
#       if {[$client sync moved ex]} { $client pte_seal retire ex; return }
#       if {[ExHeldBefore] || ![$client sync was_moved verified ex]} {
#           $client pte_seal want ex           ;# -> ExOldRead once answered
#       } else {
#           ExOldRead $client                  ;# a fresh device: old node stale
#       }
#   }
#   proc ExOldRead {client} {
#       set T [$client sync tier verified]
#       foreach {chat json ts} [ExLocalElements] {
#           catch {$T own_set ex/$chat $json $ts}  ;# puts only, at each stamp
#       }
#       foreach {key entry} [$T own_list ex/] { ExApply $client $key $entry 1 }
#       $client sync mark_moved verified ex
#       $client pte_seal retire ex
#   }
#
# Internal (the suites):
#   $client sync put NS KEY VALUE TS ?DEV? ?DEL?   an entry at a given stamp;
#       the newer wins as from a device; -> 1 when it changed something here
#   $client sync raw NS KEY       -> {value V ts T dev D del 0|1} or ""
#   $client sync quiet            -> 1 when nothing is waiting to go up

tacky::type tacky_sync {
    option -client -readonly yes
    # open | verified | secret: the open tier makes the other two.
    option -tier -default open -readonly yes

    # The payload namespace of every tier, and the open tier's node.
    typevariable NODE https://ns.another.im/sync/0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    # tier -> {node N signer S recipients R module M}
    typevariable TIERS {
        open {node https://ns.another.im/sync/0 signer usable recipients usable module sync}
        verified {node https://ns.another.im/sync/0#verified signer verified recipients usable module sync.v}
        secret {node https://ns.another.im/sync/0#secret signer compared recipients compared module sync.s}
    }
    typevariable BUCKETS 64
    # The moved types' old nodes, deleted (the header): type -> {tier node}.
    # drafts-keys/0 (every device's seal key) and the bookmarks' folders/0
    # and chatlist-channels/0 extensions are no such node.
    typevariable OLD_NODES {
        mute              {open https://ns.another.im/mute/0}
        chatpin           {open https://ns.another.im/chatpins/0}
        unread            {open https://ns.another.im/chatunread/0}
        folders           {open https://ns.another.im/folders/0}
        autofetch-senders {verified https://ns.another.im/autofetch-senders/0}
        omemo-chats       {verified https://ns.another.im/omemo-chats/0}
        omemo-trust       {verified https://ns.another.im/omemo-trust/0}
        matrix-verified   {verified https://ns.another.im/matrix-verified/0}
        matrix-secrets    {secret https://ns.another.im/matrix-secrets/0}
    }
    # Their keys in the store (a prefix; matrix-secrets is one key).
    typevariable OLD_KEYS {
        mute mute/ chatpin chatpin/ unread unread/ folders folders/
        autofetch-senders sender/ omemo-chats omemo-chat/ omemo-trust omemo-trust/
        matrix-verified matrix-verified/ matrix-secrets matrix-secrets
    }
    # Of these, the node whose item is retracted instead (the header).
    typevariable OLD_RETRACT {https://ns.another.im/mute/0 current}
    typevariable NS_DISCO_ITEMS http://jabber.org/protocol/disco#items
    typevariable NS_OWNER http://jabber.org/protocol/pubsub#owner
    # The limits (docs/protocol/sync-0.md section 2).
    typevariable MAX_KEY 1024
    typevariable MAX_VALUE 16384
    typevariable MAX_BUCKET 49152
    typevariable MAX_BYTES 1048576
    typevariable MAX_ENTRIES 4096
    # The open tier's own, since 1.4.0 (the hosts' entries: 4 MiB, by the
    # owner's ruling of 2026-12-12); the verified and secret tiers keep the
    # three above. 64 buckets of 128 KiB leave room for 4 MiB spread
    # unevenly, and a sealed bucket stays under a 256 KiB stanza.
    typevariable OPEN_MAX_BUCKET 131072
    typevariable OPEN_MAX_BYTES 4194304
    typevariable OPEN_MAX_ENTRIES 16384
    typevariable MAX_NS 64
    # Tombstones are kept this long before the bucket's newest entry (or
    # now, when that is earlier); a gc is believed up to GC_SKEW_US past
    # now less GC_US (Horizon). A stamp is believed up to GC_SKEW_US past
    # now (TooFar, since 1.4.0).
    typevariable GC_US [expr {90 * 86400 * 1000000}]
    typevariable GC_SKEW_US [expr {86400 * 1000000}]
    # A publish refused for good: nothing is tried again until the
    # next write, merge or connect.
    typevariable PUBLISH_FINAL {
        feature-not-implemented service-unavailable not-allowed forbidden not-authorized
        not-acceptable policy-violation bad-request precondition-not-met conflict
    }
    # Buckets fetched per request.
    typevariable FETCH_BATCH 8

    variable client
    # This tier: its name, node, signer and recipient rules, module store.
    variable Tier open
    variable Node ""
    variable Signer usable
    variable Recipients usable
    variable MODULE sync
    # The open tier's: name -> the tier's store (itself for open).
    variable Tiers {}
    # {prefix cmd} for each watch of a `tacky` key prefix.
    variable Watches {}
    # Items signed by a device of ours not verified here (verified-signer
    # tiers), or refused (every tier): bid, and `head`, -> the device it says
    # signed it, "" for none; read again when our trust changes.
    variable Unverified {}
    # bid -> {ts T dev D} of an unverified bucket left on the node, kept in
    # the head this device puts up over an unverified one (sha "": read it).
    variable UnverifiedLines {}
    # 1 while the read under way is a session's (<Ready>, a resume that
    # cut the read, an identity made), or the one after the user verified one
    # more of our devices: only these publish over an unverified item.
    variable SessionRead 0
    # Our devices the user had verified when last looked at, and 1 while the
    # re-read to come is for one more of them.
    variable Verified {}
    variable RereadOver 0
    # A re-read's buckets to fetch by id whatever the head says: those the
    # read before left out as unverified or not openable here (a head put
    # up since, ours say, need not name them).
    variable Again {}
    # 1 when this read found the head unverified.
    variable HeadUnverified 0
    # bid -> {entries {NS\0KEY {value V ts T dev D del 0|1 u 0|1 up S}} gc G gcat A}:
    # `up` the seal stamp of the item that carried the entry here (merged
    # from it, or this device's publish of it; Forgets); `gcat` the stamp
    # at which the horizon here last moved (the item that moved it, or the
    # clock here when Compact did; Stale).
    variable Buckets {}
    # The seal stamp of the item Open opened last, `far` for one too far
    # ahead (TooFar).
    variable OpenedTs ""
    # bid -> the SHA-256 (base64) of the bucket's plaintext as last read
    # from or published to the node.
    variable Seen {}
    # bid -> {ts T dev D sha S size N}: the newest head line known.
    variable Head {}
    # bid -> 1: changed here, not yet on the node.
    variable Dirty {}
    # 1 when the head on the node is behind what this device knows.
    variable HeadDirty 0
    # The newest stamp seen or written.
    variable Hlc 0
    # 1 until HealEntries has looked at what Load read.
    variable FarHeld 0
    # EKEY -> 1: this device's entries HealEntries stamped now this load,
    # which their owner may lower (own_lower).
    variable HealedOwn {}
    # bid -> microseconds when this device's copy last went up over an item
    # of the bucket it could not read (unverified, its fetch failed, or
    # unreadable past the grace or its signer gone): for GC_US after, the copy is not compacted
    # and carries no gc (OverUnread), since it does not descend from what
    # the node held. Kept in the module state.
    variable Over {}
    # local | offline | reading | ready
    variable State offline
    # 1 when the stream went down during the connect's read: a resume
    # reads again (OnResumed).
    variable ReadCut 0
    # When the stream last went down (OnDown, tacky::clock milliseconds): a
    # stream the conn says became ready after it is up, whether or not its
    # <Ready> or <Resumed> reached us (StreamUp). The watch over a read
    # (ReadOverdue) and the reads made for it; and 1 while a change waits
    # for the read and that was logged (Waiting).
    variable DownAt 0
    variable ReadToken ""
    variable ReadTries 0
    variable WaitTold 0
    # 1 while the tier is local only because the read found no OMEMO
    # identity (StartRead): one made since without <IdentityReady> reaching
    # us is taken up at the next change (Waiting).
    variable LocalNoId 0
    # Buckets of this read still to come back.
    variable Fetching {}
    # Items of the node not openable here (not sealed to this device yet,
    # or signed by an own device whose identity is not in yet): bid -> 1,
    # and 1 for the head. Such a bucket is not published over and the
    # head not at all until they open (a re-read when our devices change).
    variable UnreadBids {}
    # This read's failures (an error other than item-not-found): 1 when the
    # head or every bucket could not be fetched, else bid -> 1 for each
    # bucket whose fetch failed. What the node holds there is unknown here
    # (blocked, failed).
    variable ReadFailed 0
    variable FailedBids {}
    variable HeadUnread 0
    # bid -> what the item refused there was judged by (JudgedBy), so that a
    # trust list told with nothing new in it reads nothing again (Rejudge).
    variable Judged {}
    # When each was first found unreadable (ms; "head" for the head), kept
    # across sessions and restarts in the module state. Past
    # UNREAD_GRACE_MS it holds nothing back any more: the device that sealed
    # it had that long to seal it again for us, and every device keeps its
    # own entries, so a bucket gone up over one lacking them is put right
    # by that device's merge when it is back (section 4 of the spec).
    variable UnreadSince {}
    variable GraceToken ""
    variable RereadWanted 0
    # The pending re-read (after idle); "" for none.
    variable RereadToken ""
    variable PublishToken ""
    variable MergeToken ""
    # 1 while a chat marked unread here, or its mark taken away, is not on
    # the server yet: our inactive devices are woken for it, as for a read
    # (mds.tcl wakeOthers), once the head is there, the last event of it.
    # Other entries wait until the device is looked at.
    variable MarkOwed 0
    # A refused bucket publish tried again (OnPublished): the token and the
    # wait before the next try (0 while nothing failed).
    variable RetryToken ""
    variable RetryMs 0
    variable HeadToken ""
    variable ReadSerial 0
    # 1 once a publish was refused for want of PEP this connection.
    variable NoPepTold 0
    # Buckets published and not yet answered: bid -> {ts sha size}
    variable InFlight {}
    # 1 while the head is on its way up.
    variable HeadOut 0
    # Keys of libtacky's own the store had no room for (own_set, FULL) and
    # has not taken since: KEY -> 1 (Unput).
    variable OwnRefused {}
    # The open tier's, for the old nodes: type -> 1 for each whose delete
    # waits for its tier (OldRun), type -> 1 for each whose delete this
    # session sent, and 1 once this session listed our nodes (OldSweep).
    # All start over at <Ready>, never at a resume.
    variable OldDue {}
    variable OldTried {}
    variable OldSwept 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set Tier $options(-tier)
        if {![dict exists $TIERS $Tier]} { error "sync: no tier $Tier" }
        set spec [dict get $TIERS $Tier]
        set Node [dict get $spec node]
        set Signer [dict get $spec signer]
        set Recipients [dict get $spec recipients]
        set MODULE [dict get $spec module]
        $client pubsub handler $Node -own-only [mymethod OnEvent]
        $client caps addFeature $Node+notify
        $client pte_seal resealable $Node max $Signer $Recipients
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self <Interrupted> [mymethod OnDown]
        $client bus subscribe $self omemo:<TrustList> [mymethod OnTrustList]
        $client bus subscribe $self omemo:<IdentityReady> [mymethod OnIdentity]
        $self Load
        if {$Tier eq "open"} {
            $client bus subscribe $self sync:<Settled> [mymethod OnTierSettled]
            dict set Tiers open $self
            foreach t {verified secret} {
                dict set Tiers $t [tacky_sync ${self}.$t -client $client -tier $t]
            }
        }
    }

    destructor {
        foreach t [list $PublishToken $MergeToken $HeadToken $GraceToken $RetryToken $ReadToken $RereadToken] { tacky::clock after cancel $t }
        catch {$client pubsub unhandler $Node}
        catch {$client bus unsubscribe $self}
        dict for {name t} $Tiers {
            if {$t ne $self} { catch {$t destroy} }
        }
    }

    # -- the move of an old list (the header) --------------------------------

    method moved {type} {
        if {[catch {$client setting get -key sync_moved:$type} v]} { return 0 }
        expr {$v eq "1"}
    }

    method was_moved {tier type} {
        set e [[$self tier $tier] own_get moved/$type]
        expr {$e ne "" && ![dict get $e del]}
    }

    # How this device's read of TYPE's old node went (old_read): 1, 0, or
    # "" for none made.
    method OldWasRead {type} {
        if {[catch {$client setting get -key sync_old_read:$type} v]} { return "" }
        return $v
    }

    method old_read {node took} {
        dict for {type spec} $OLD_NODES {
            if {[lindex $spec 1] eq $node} { $client setting set -key sync_old_read:$type -value $took }
        }
        return
    }

    # The keys of this tier under PREFIX the store had no room for, and
    # forgets: 1 when there was one.
    method Unput {prefix} {
        set any 0
        foreach k [dict keys $OwnRefused] {
            if {[HasPrefix $k $prefix]} { dict unset OwnRefused $k; set any 1 }
        }
        return $any
    }

    method mark_moved {tier type} {
        set old [dict exists $OLD_NODES $type]
        if {$old && [[$self tier $tier] Unput [dict get $OLD_KEYS $type]]} {
            return -code error -errorcode {TACKY SYNC FULL} "sync: the store did not take the whole list of $type"
        }
        # An old node's marker waits for the list to be up (OldRun).
        if {!$old && ![$self was_moved $tier $type]} {
            [$self tier $tier] own_set moved/$type "{}"
        }
        $client setting set -key sync_moved:$type -value 1
        $self OldWant $type
        return
    }

    # -- the old nodes deleted (the header) --------------------------------------

    # A tier's read is in with a live session: the old node of each type
    # of it this device moved before goes now, if it has not gone; and one
    # put back since, once our nodes are listed.
    method OnTierSettled {args} {
        if {[dict getdef $args -state ""] ne "ready"} return
        set tier [dict getdef $args -tier ""]
        dict for {type spec} $OLD_NODES {
            if {[lindex $spec 0] eq $tier && (![$self OldDeleted $type] || [$self Unmarked $type])} {
                $self OldWant $type
            }
        }
        if {$tier eq "open"} { $self OldSweep }
        $self OldRun
    }

    method OldDeleted {type} {
        expr {![catch {$client setting get -key sync_old_deleted:$type} v] && $v eq "1"}
    }

    # 1 when this device moved TYPE after reading its old node, and the tier
    # does not say so yet.
    method Unmarked {type} {
        expr {[$self moved $type] && [$self OldWasRead $type] eq "1"
              && ![$self was_moved [lindex [dict get $OLD_NODES $type] 0] $type]}
    }

    # TYPE's old node is to go, when this device moved it and this session
    # has not tried.
    method OldWant {type} {
        if {![dict exists $OLD_NODES $type] || [dict exists $OldTried $type] || ![$self moved $type]} return
        dict set OldDue $type 1
        $self OldRun
    }

    # The deletes that wait, each sent once its tier is live (never a local
    # one), was read, and has nothing left to go up: at a wish, at a tier's
    # settling, whenever a tier's head is up and when another device's copy
    # comes. A bucket or head this device cannot open holds them back as it
    # does its other changes, UNREAD_GRACE_MS at most. A device that read the
    # node writes moved/TYPE first, and only now, its list being on the
    # server: another device goes by that word alone and deletes. The
    # delete then waits for the marker's own publish. None is written for a
    # node this device could not read: the next device reads it for itself.
    method OldRun {} {
        foreach type [dict keys $OldDue] {
            lassign [dict get $OLD_NODES $type] tier node
            set T [$self tier $tier]
            if {![$T live] || [$T failed] || ![$T quiet]} continue
            if {[$self Unmarked $type]} {
                if {[catch {$T own_set moved/$type "{}"} err]} {
                    jlog inform "sync: $type is not marked moved for the account, tried again next session: $err"
                    dict unset OldDue $type
                }
                continue
            }
            dict unset OldDue $type
            set read [$self OldWasRead $type]
            if {$read ne "1" && ($read eq "0" || ![$self was_moved $tier $type])} {
                jlog debug "sync: the old node $node stays: this device could not read it"
                continue
            }
            dict set OldTried $type 1
            set item [dict getdef $OLD_RETRACT $node ""]
            if {$item eq ""} {
                set payload [j pubsub -ns $NS_OWNER { j delete -node $node }]
            } else {
                set payload [j pubsub -ns $NS_PUBSUB { j retract -node $node { j item -id $item } }]
            }
            $client iq request -type set -to [$client bare] -payload $payload \
                -command [mymethod OnOldDeleted $type $node]
        }
    }

    # Once a session, on a device that deleted before: our PEP nodes listed.
    method OldSweep {} {
        if {$OldSwept || (![catch {$client anonymous} anon] && $anon)} return
        set any 0
        foreach type [dict keys $OLD_NODES] { if {[$self OldDeleted $type]} { set any 1 } }
        if {!$any} return
        set OldSwept 1
        $client iq request -type get -to [$client bare] \
            -payload [j query -ns $NS_DISCO_ITEMS] -command [mymethod OnOldListed]
    }

    method OnOldListed {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} return
        set there [xsearch $stanza query -ns $NS_DISCO_ITEMS item -gather @node]
        dict for {type spec} $OLD_NODES {
            set node [lindex $spec 1]
            if {$node ni $there || ![$self moved $type]} continue
            if {![dict exists $OLD_RETRACT $node]} {
                $self OldWant $type
                continue
            }
            $client iq request -type get -to [$client bare] \
                -payload [j query -ns $NS_DISCO_ITEMS -node $node] \
                -command [mymethod OnOldItems $type]
        }
    }

    # An error says nothing of the items: Openfire lists the node and answers
    # item-not-found for them. Retracted then, once this session; an empty
    # node answers that with item-not-found too.
    method OnOldItems {type stanza} {
        if {[xsearch $stanza -get @type] ne "result"
                || [llength [xsearch $stanza query -ns $NS_DISCO_ITEMS item]]} { $self OldWant $type }
    }

    method OnOldDeleted {type node stanza} {
        set again [$self OldDeleted $type]
        set gone 1
        if {[xsearch $stanza -get @type] ne "result"} {
            set cond [dict get [stanza_error $stanza] condition]
            # One put back: the next session lists it again.
            if {$again} {
                if {$cond ne "item-not-found"} {
                    jlog inform "sync: the old node $node was not deleted ($cond), tried again at the next session"
                }
                return
            }
            if {[xsearch $stanza error -get @type] eq "wait"} {
                jlog inform "sync: the old node $node was not deleted ($cond), tried again at the next session"
                return
            }
            if {$cond ni {item-not-found feature-not-implemented service-unavailable}} {
                if {[catch {$client setting get -key sync_old_deleted:$type} v] || $v ne "0"} {
                    jlog inform "sync: the old node $node was not deleted ($cond), tried again at the next session"
                    catch {$client setting set -key sync_old_deleted:$type -value 0}
                    return
                }
                jlog inform "sync: the old node $node was not deleted ($cond) and is left"
                set gone 0
            }
        }
        if {$again} {
            jlog inform "sync: the old node $node, put back by a device on 1.3, is gone again"
            return
        }
        if {$gone} { jlog inform "sync: the old node $node is gone" }
        if {[catch {$client setting set -key sync_old_deleted:$type -value 1} err]} {
            jlog warn "sync: could not mark the old node $node deleted: $err"
        }
    }

    # The tier's store: open (this one), verified or secret.
    method tier {name} {
        if {$Tier ne "open"} { return [$client sync tier $name] }
        if {![dict exists $Tiers $name]} {
            return -code error -errorcode {TACKY SYNC BAD_TIER} "sync tier: open, verified or secret, not $name"
        }
        dict get $Tiers $name
    }

    # -- persistence -------------------------------------------------------

    method Store {} { $client store }
    method Acc {} { $client account_id }

    method Load {} {
        set Buckets {}
        set Seen {}
        set Head {}
        set Dirty {}
        set Over {}
        set UnreadSince {}
        if {[catch {[$self Store] module_prefix [$self Acc] $MODULE} rows]} return
        foreach {key value} $rows {
            set text [encoding convertfrom utf-8 $value]
            if {[catch {dict size $text}]} continue
            switch -glob -- $key {
                b:* {
                    set bid [string range $key 2 end]
                    if {![IsBid $bid]} continue
                    set b [dict create entries [dict getdef $text entries {}] gc [dict getdef $text gc 0]]
                    if {[dict exists $text gcat]} { dict set b gcat [dict get $text gcat] }
                    dict set Buckets $bid $b
                    if {[dict getdef $text seen ""] ne ""} { dict set Seen $bid [dict get $text seen] }
                    if {[dict getdef $text dirty 0]} { dict set Dirty $bid 1 }
                }
                state {
                    set Head [dict getdef $text head {}]
                    set HeadDirty [dict getdef $text head_dirty 0]
                    set Hlc [dict getdef $text hlc 0]
                    set Over [dict getdef $text over {}]
                    set UnreadSince [dict getdef $text unread {}]
                }
            }
        }
        $self Heal
        $self Carried
    }

    # What a store kept before 1.4.0 took any stamp (TooFar): a head line
    # so stamped is stamped now, the head to go up again; a clock so far
    # ahead is now; the entries, once this device's id is known
    # (HealEntries). Saved so.
    method Heal {} {
        set now [tacky::clock microseconds]
        set state 0
        if {[catch {
            dict for {bid l} $Head {
                if {[TooFar [dict get $l ts]]} {
                    dict set Head $bid ts $now
                    set HeadDirty 1
                    set state 1
                }
            }
        }]} { set Head {}; set HeadDirty 1; set state 1 }
        if {![string is entier -strict $Hlc] || [TooFar $Hlc]} {
            set Hlc $now
            set state 1
        }
        if {$state} { $self SaveState }
        set FarHeld 1
        if {[$self Dev] != 0} { $self HealEntries }
    }

    # An entry kept stamped too far ahead (TooFar, a store of before
    # 1.4.0): one this device wrote (its dev ours) is stamped now and goes
    # up again, so the user's writes made from the shifted clock are kept;
    # another device's keeps its value here but is stamped 1, which any
    # real write beats, and is neither marked unsent nor put up: the
    # device that wrote it heals its own when it is fixed. Once per load,
    # with this device's id known (Heal, StartRead).
    method HealEntries {} {
        if {!$FarHeld} return
        set dev [$self Dev]
        if {$dev == 0} return
        set FarHeld 0
        set now [tacky::clock microseconds]
        dict for {bid b} $Buckets {
            set changed 0
            set mine 0
            if {[catch {
                dict for {k e} [dict get $b entries] {
                    if {![TooFar [dict get $e ts]]} continue
                    if {[dict get $e dev] == $dev} {
                        dict set b entries $k [dict replace $e ts $now u 1]
                        dict set HealedOwn $k 1
                        set mine 1
                    } else {
                        dict set b entries $k [dict replace $e ts 1 u 0]
                    }
                    set changed 1
                }
            }]} continue
            if {!$changed} continue
            dict set Buckets $bid $b
            if {$mine} { dict set Dirty $bid 1 }
            $self SaveBucket $bid
        }
        if {$Hlc < $now} {
            set Hlc $now
            $self SaveState
        }
    }

    # What a store kept before `up` and `gcat` were (1.4.0's release
    # candidates): carried, or moved, by an item at or below the newest
    # stamp this device saw (Hlc, healed first). One kept stamped too far
    # ahead (TooFar: an item sealed so, before Open bounded it) counts as
    # carried, or moved, now.
    method Carried {} {
        set now [tacky::clock microseconds]
        dict for {bid b} $Buckets {
            set entries [dict get $b entries]
            dict for {k e} $entries {
                if {![dict exists $e up]} {
                    dict set entries $k up $Hlc
                } elseif {[TooFar [dict get $e up]]} {
                    dict set entries $k up $now
                }
            }
            dict set b entries $entries
            if {![dict exists $b gcat]} {
                dict set b gcat $Hlc
            } elseif {[TooFar [dict get $b gcat]]} {
                dict set b gcat $now
            }
            dict set Buckets $bid $b
        }
    }

    method SaveBucket {bid} {
        set acc [$self Acc]
        if {![dict exists $Buckets $bid]} {
            set op [::tacky::core::storage::op_module_delete $acc $MODULE b:$bid]
        } else {
            set b [dict get $Buckets $bid]
            dict set b seen [dict getdef $Seen $bid ""]
            dict set b dirty [dict exists $Dirty $bid]
            set op [::tacky::core::storage::op_module_put_text $acc $MODULE b:$bid $b]
        }
        catch {[$self Store] commit [list $op]}
    }

    method SaveState {} {
        catch {[$self Store] commit [list [::tacky::core::storage::op_module_put_text [$self Acc] \
            $MODULE state [dict create head $Head head_dirty $HeadDirty hlc $Hlc over $Over unread $UnreadSince]]]}
    }

    # This device's copy of $bid went up over an item it could not read, or
    # another device's now stands where one was.
    method MarkOver {bid} {
        dict set Over $bid [tacky::clock microseconds]
        $self SaveState
    }

    # 1 while the mark of $bid (MarkOver) is younger than GC_US; an older
    # one is dropped.
    method OverUnread {bid} {
        if {![dict exists $Over $bid]} { return 0 }
        if {[tacky::clock microseconds] - [dict get $Over $bid] < $GC_US} { return 1 }
        dict unset Over $bid
        return 0
    }

    # -- the clock -----------------------------------------------------------

    # The clock's next tick. It follows other devices' stamps up to half
    # GC_SKEW_US past now (Saw), so a write here is never one a sibling a
    # little behind leaves out (TooFar); a clock further ahead (this
    # device's own was ahead for a while) is now again.
    method Tick {} {
        set now [tacky::clock microseconds]
        if {$Hlc > $now + $GC_SKEW_US / 2} { set Hlc $now }
        set Hlc [expr {$now > $Hlc ? $now : $Hlc + 1}]
        return $Hlc
    }

    # A stamp for this device's write of (ns, key): the next tick, or just
    # past the entry held for the key when that is later (it may be up to
    # GC_SKEW_US ahead), so the write wins.
    # An entry so stamped may sit ahead of Hlc, and so of the seal stamp
    # of the publish that carries it: it stays u 1 (and gets no `up`) until
    # a later publish's stamp passes it (OnPublished), at most a day on;
    # meanwhile no copy's gc drops it here, which is all u 1 means.
    method Stamp {ns key} {
        set ts [$self Tick]
        set cur [$self raw $ns $key]
        if {$cur ne "" && [dict get $cur ts] >= $ts && ![TooFar [dict get $cur ts]]} {
            set ts [expr {[dict get $cur ts] + 1}]
        }
        return $ts
    }

    # A stamp seen; one too far ahead (TooFar) is not believed, and the
    # clock follows one at most half GC_SKEW_US past now (Tick).
    method Saw {ts} {
        if {![string is entier -strict $ts] || [TooFar $ts]} return
        set most [expr {[tacky::clock microseconds] + $GC_SKEW_US / 2}]
        if {$ts > $most} { set ts $most }
        if {$ts > $Hlc} { set Hlc $ts }
    }

    # 1 when stamp $ts (microseconds) is more than GC_SKEW_US past now: a
    # device whose clock is that far ahead, or one that lies, wrote it.
    # Such a stamp is never taken: not into the clock, an entry or a head
    # line (since 1.4.0).
    proc TooFar {ts} {
        expr {$ts > [tacky::clock microseconds] + $GC_SKEW_US}
    }

    # A device id as an entry or head line may carry it, 0 for another.
    proc DevOf {dev} {
        expr {[string is entier -strict $dev] && $dev >= 0 && $dev <= 0x7fffffff ? $dev : 0}
    }

    method Dev {} {
        if {[catch {[$client omemo handle] device_id} d] || ![string is entier -strict $d]} { return 0 }
        return $d
    }

    # -- keys and buckets ----------------------------------------------------

    proc IsBid {bid} { regexp {^b[0-3][0-9a-f]$} $bid }

    proc BidOf {ns key} {
        set h [::tacky::crypto::digest sha-256 [encoding convertto utf-8 "$ns\x00$key"]]
        binary scan $h c first
        format b%02x [expr {($first & 0xff) % 64}]
    }

    proc EKey {ns key} { return "$ns\x00$key" }

    proc Newer {a b} {
        # 1 when entry a beats entry b ("" loses to anything).
        if {$b eq ""} { return 1 }
        if {$a eq ""} { return 0 }
        set ta [dict get $a ts]; set tb [dict get $b ts]
        if {$ta != $tb} { return [expr {$ta > $tb}] }
        expr {[dict get $a dev] > [dict get $b dev]}
    }

    proc ValidNs {ns host} {
        if {$ns eq "shared"} { return 1 }
        if {$ns eq "tacky"} { return [expr {!$host}] }
        expr {[string length $ns] <= 64 && [regexp {^[a-z0-9][a-z0-9.-]*$} $ns]}
    }

    proc ValidKey {key} {
        set n [string length [encoding convertto utf-8 $key]]
        expr {$n >= 1 && $n <= 1024 && ![regexp {[\x00-\x1f\x7f]} $key]}
    }

    # Text XML 1.0 can carry: tab, LF, CR and U+0020.. without the
    # surrogates and U+FFFE/U+FFFF.
    proc ValidValue {value} {
        if {[string length [encoding convertto utf-8 $value]] > 16384} { return 0 }
        expr {![regexp {[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]} $value]}
    }

    proc EntrySize {ekey e} {
        expr {[string length [encoding convertto utf-8 $ekey]] - 1
              + [string length [encoding convertto utf-8 [dict get $e value]]]}
    }

    # {entries bytes bucket}: this tier's limits (the open tier's are its own).
    method Limits {} {
        if {$Tier eq "open"} { return [list $OPEN_MAX_ENTRIES $OPEN_MAX_BYTES $OPEN_MAX_BUCKET] }
        list $MAX_ENTRIES $MAX_BYTES $MAX_BUCKET
    }

    method Totals {} {
        set n 0
        set bytes 0
        dict for {bid b} $Buckets {
            dict for {k e} [dict get $b entries] {
                incr n
                incr bytes [EntrySize $k $e]
            }
        }
        list $n $bytes
    }

    # -- the plaintexts --------------------------------------------------------

    # The bucket's entries as published: tombstones older than GC_US before
    # the newest entry dropped, `gc` the horizon (kept from the node's when
    # that is later). An entry stamped ahead of now (a device whose clock
    # is ahead wrote it) moves the horizon no further than now.
    method Compact {bid} {
        set b [dict get $Buckets $bid]
        set entries [dict get $b entries]
        set newest 0
        dict for {k e} $entries { if {[dict get $e ts] > $newest} { set newest [dict get $e ts] } }
        set horizon [expr {min($newest, [tacky::clock microseconds]) - $GC_US}]
        set gc [Horizon [dict getdef $b gc 0]]
        if {$horizon > $gc} {
            set kept {}
            set dropped 0
            dict for {k e} $entries {
                if {[dict get $e del] && [dict get $e ts] < $horizon} { set dropped 1; continue }
                dict set kept $k $e
            }
            if {$dropped} {
                set entries $kept
                set gc $horizon
                dict set b gcat [expr {max($Hlc, [tacky::clock microseconds])}]
            }
        }
        dict set Buckets $bid [dict create entries $entries gc $gc gcat [dict getdef $b gcat 0]]
    }

    # No gc while the copy went up over an item this device could not read
    # (OverUnread): a horizon would tell the node's readers that what the
    # copy lacks was deleted, and it never held what that item held.
    method BucketXml {bid} {
        set b [dict get $Buckets $bid]
        set entries [dict get $b entries]
        set gc [dict get $b gc]
        set attrs [list -id $bid]
        if {$gc > 0 && ![$self OverUnread $bid]} { lappend attrs -gc $gc }
        ::tacky::core::xml::write [j bucket -ns $NODE {*}$attrs {
            foreach k [lsort [dict keys $entries]] {
                set e [dict get $entries $k]
                lassign [split $k \x00] ns key
                set a [list -space $ns -k $key -ts [dict get $e ts] -dev [dict get $e dev]]
                if {[dict get $e del]} {
                    j e {*}$a -del 1
                } else {
                    j e {*}$a -body [dict get $e value]
                }
            }
        }]
    }

    method HeadXml {} {
        ::tacky::core::xml::write [j head -ns $NODE -buckets $BUCKETS {
            foreach bid [lsort [dict keys $Head]] {
                set l [dict get $Head $bid]
                j b -id $bid -ts [dict get $l ts] -dev [dict get $l dev] \
                    -sha [dict get $l sha] -size [dict get $l size]
            }
        }]
    }

    proc Sha {text} {
        binary encode base64 [::tacky::crypto::digest sha-256 [encoding convertto utf-8 $text]]
    }

    # {entries .. gc G far {EKEY ..}} of a bucket's plaintext, `far` the
    # keys of entries left out for a stamp too far ahead (TooFar); an
    # error for one that is no bucket of ours (or of another layout).
    proc ParseBucket {xml itemId} {
        if {[catch {::tacky::core::xml::parse $xml} n] || [dict get $n tag] ne "bucket"
                || [dict get $n ns] ne $NODE} {
            error "not a bucket"
        }
        if {[xsearch $n -get @id] ne $itemId} { error "a bucket under another id" }
        set gc [xsearch $n -get @gc]
        if {![string is entier -strict $gc] || $gc < 0} { set gc 0 }
        set entries {}
        set far {}
        xsearch $n e -script en {
            set ns [xsearch $en -get @space]
            set key [xsearch $en -get @k]
            set ts [xsearch $en -get @ts]
            set dev [xsearch $en -get @dev]
            if {![ValidNs $ns 0] || ![ValidKey $key]} continue
            if {![string is entier -strict $ts] || $ts <= 0} continue
            set dev [DevOf $dev]
            if {[BidOf $ns $key] ne $itemId} continue
            if {[TooFar $ts]} {
                lappend far [EKey $ns $key]
                continue
            }
            set del [expr {[xsearch $en -get @del] in {1 true}}]
            set value [if {!$del} {xsearch $en -get body}]
            if {!$del && ![ValidValue $value]} continue
            set k [EKey $ns $key]
            set e [dict create value $value ts $ts dev $dev del $del u 0]
            if {[Newer $e [dict getdef $entries $k ""]]} { dict set entries $k $e }
        }
        dict create entries $entries gc $gc far $far
    }

    # bid -> {ts T dev D sha S size N} of the head's plaintext; a line
    # stamped too far ahead (TooFar) keeps its digest, so its bucket is
    # still fetched, with `far 1` (MergeHead); an error for one that is no
    # head of ours.
    proc ParseHead {xml} {
        if {[catch {::tacky::core::xml::parse $xml} n] || [dict get $n tag] ne "head"
                || [dict get $n ns] ne $NODE} {
            error "not a head"
        }
        if {[xsearch $n -get @buckets] ne $BUCKETS} { error "another layout" }
        set out {}
        xsearch $n b -script bn {
            set bid [xsearch $bn -get @id]
            set ts [xsearch $bn -get @ts]
            set dev [xsearch $bn -get @dev]
            set size [xsearch $bn -get @size]
            if {![IsBid $bid] || ![string is entier -strict $ts]} continue
            set dev [DevOf $dev]
            if {![string is entier -strict $size] || $size < 0 || $size > 0x7fffffff} { set size 0 }
            set l [dict create ts $ts dev $dev sha [xsearch $bn -get @sha] size $size]
            if {[TooFar $ts]} { dict set l far 1 }
            dict set out $bid $l
        }
        return $out
    }

    # -- the session -----------------------------------------------------------

    method OnReady {args} {
        set OldDue {}
        set OldTried {}
        set OldSwept 0
        set ReadTries 0
        $self StartRead 1
    }

    # A read of the store; $session 1 for a session's (not a re-read for
    # our trust's sake, which publishes over unverified items with $over 1).
    method StartRead {session {over 0}} {
        # A device the user verified since the last read (offline, or while a
        # read ran) is answered by this one.
        set SessionRead [expr {$session || $over || $RereadOver}]
        set RereadOver 0
        set Verified [$self VerifiedOwn]
        set Again {}
        if {!$session} {
            foreach bid [concat [dict keys $Unverified] [dict keys $UnreadBids]] {
                if {[IsBid $bid] && $bid ni $Again} { lappend Again $bid }
            }
        }
        set Unverified {}
        set Judged {}
        set UnverifiedLines {}
        set HeadUnverified 0
        incr ReadSerial
        set ReadCut 0
        set NoPepTold 0
        tacky::clock after cancel $RetryToken
        set RetryToken ""
        set RetryMs 0
        set Fetching {}
        set UnreadBids {}
        set HeadUnread 0
        set ReadFailed 0
        set FailedBids {}
        # UnreadSince stays: the grace counts from the first read that
        # found an item unreadable, across sessions (ReadDone, Load).
        tacky::clock after cancel $GraceToken
        set GraceToken ""
        set RereadWanted 0
        set InFlight {}
        set HeadOut 0
        if {![catch {$client anonymous} anon] && $anon} { set State local; return }
        $self HealEntries
        if {[$self Dev] == 0} {
            jlog inform "sync: the $Tier tier stays on this device for now: no OMEMO identity yet"
            set State local
            set LocalNoId 1
            $self Settle
            return
        }
        set State reading
        set LocalNoId 0
        set serial $ReadSerial
        incr ReadTries
        tacky::clock after cancel $ReadToken
        set ReadToken [tacky::clock after $::tacky_sync::READ_WAIT_MS [mymethod ReadOverdue $serial]]
        if {[catch {
            $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
                j items -node $Node { j item -id head }
            }] -command [mymethod SignersIn $serial [mymethod OnHeadRead $serial]]
        } err]} {
            jlog inform "sync: the $Tier tier's read could not be asked: $err"
        }
    }

    # The read $serial is still out after READ_WAIT_MS (an answer lost, a
    # handler never called): read again, and after READ_TRIES reads taken
    # as a failed one, so the changes made here go up (ReadDone) rather
    # than wait for good without a word (#115: drafts stopped going up
    # from one desktop until it was restarted). With the stream down the
    # watch waits on.
    method ReadOverdue {serial} {
        set ReadToken ""
        if {$serial != $ReadSerial || $State ne "reading"} return
        if {$ReadTries < $::tacky_sync::READ_TRIES} {
            jlog inform "sync: the $Tier tier's read did not answer in $::tacky_sync::READ_WAIT_MS ms; reading again"
            $self StartRead $SessionRead
            return
        }
        jlog inform "sync: the $Tier tier's read did not answer $ReadTries times; taken as failed"
        set ReadFailed 1
        set Fetching {}
        $self ReadDone
    }

    # Whether the stream marked down (OnDown) is up after all: the conn has
    # a stream that became ready since, whose <Ready> or <Resumed> never
    # reached this module.
    method StreamUp {} {
        expr {![catch {$client conn connected_since} since] && [string is entier -strict $since]
              && $since > 0 && $since > $DownAt}
    }

    # A change made while it cannot go up (State not ready): said once per
    # wait, and a wait that cannot end by itself is ended -- a stream up
    # whose ready went unheard reads the store, as does one with an OMEMO
    # identity now where the read found none.
    method Waiting {} {
        switch -- $State {
            offline {
                if {[$self StreamUp]} {
                    jlog inform "sync: the $Tier tier was marked offline but the stream is up; reading the store"
                    set ReadTries 0
                    $self StartRead 1
                    return
                }
            }
            local {
                if {$LocalNoId && [$self Dev] != 0
                        && ![catch {$client conn state} cs] && $cs eq "connected"} {
                    jlog inform "sync: the $Tier tier was local for want of an OMEMO identity, which is here now; reading the store"
                    set ReadTries 0
                    $self StartRead 1
                    return
                }
            }
        }
        if {!$WaitTold} {
            set WaitTold 1
            jlog inform "sync: a change to the $Tier tier waits ($State)"
        }
    }

    method OnResumed {args} {
        if {$ReadCut} {
            # The read's answers were dropped with its serial (OnDown): the
            # store was never read this session.
            set ReadCut 0
            set ReadTries 0
            $self StartRead 1
            return
        }
        if {$State eq "offline"} {
            set State [expr {[$self Dev] == 0 ? "local" : "ready"}]
        }
        $self Settle
    }

    method OnDown {args} {
        set DownAt [tacky::clock milliseconds]
        tacky::clock after cancel $ReadToken
        set ReadToken ""
        if {$State eq "reading"} { set ReadCut 1 }
        if {$State ne "local"} { set State offline }
        set Fetching {}
        set InFlight {}
        set HeadOut 0
        incr ReadSerial
        tacky::clock after cancel $PublishToken
        tacky::clock after cancel $MergeToken
        tacky::clock after cancel $HeadToken
        set PublishToken ""
        set MergeToken ""
        set HeadToken ""
        tacky::clock after cancel $GraceToken
        set GraceToken ""
        tacky::clock after cancel $RetryToken
        set RetryToken ""
        set RetryMs 0
    }

    # An identity made after the read: the store can be sealed now.
    method OnIdentity {args} {
        if {$State eq "local" && [$client conn state] eq "connected"} { $self StartRead 1 }
    }

    # Our own devices changed: an item not sealed to this device may be now.
    method OnTrustList {args} {
        if {![dict exists $args -jid] || [jid norm [dict get $args -jid]] ne [$client bare]} return
        set was $Verified
        set Verified [$self VerifiedOwn]
        foreach dev $Verified { if {$dev ni $was} { set RereadOver 1 } }
        if {$State eq "reading" && $RereadOver} { set RereadWanted 1; return }
        if {![dict size $UnreadBids] && !$HeadUnread && ![dict size $Unverified]} {
            set RereadOver 0
            return
        }
        if {$State eq "reading"} { set RereadWanted 1; return }
        if {!$RereadOver && ![$self Rejudge]} return
        if {$State eq "ready" && !$RereadWanted} {
            set RereadWanted 1
            set RereadToken [tacky::clock after idle [mymethod Reread]]
        }
    }

    method Reread {} {
        set RereadToken ""
        set RereadWanted 0
        set over $RereadOver
        set RereadOver 0
        if {$State eq "ready" && ([dict size $UnreadBids] || $HeadUnread || [dict size $Unverified])} {
            $self StartRead 0 $over
        }
    }

    # Whether another read may say something new of what the last one left
    # out. A refused item (Unverified) is judged by its signer's key and
    # trust here: with neither changed since it was refused it is refused
    # again, and the reads of it were the whole tier each time, one for every
    # trust list a sign-in tells. What waits for a key is read as ever.
    method Rejudge {} {
        if {[dict size $UnreadBids] || $HeadUnread} { return 1 }
        set now [$self OwnTrusts]
        dict for {bid dev} $Unverified {
            lassign [dict getdef $Judged $bid ""] code was
            if {[$self JudgedBy $now $dev $code] ne $was} { return 1 }
        }
        return 0
    }

    # What an item signed by DEV is judged by, TRUSTS being OwnTrusts: blind
    # trust and whether it holds, the device's own trust and key, and whether
    # it is on our list at all. One left out only as the user did not
    # verify its signer (CODE UNVERIFIED, Open) is judged by whether they
    # did: the keys of our other devices coming in change nothing of it.
    method JudgedBy {trusts dev code} {
        if {$code eq "UNVERIFIED"} {
            return [list [expr {$dev in [$self VerifiedOwn]}] [$self Listed $dev]]
        }
        list [dict getdef $trusts "" ""] [dict getdef $trusts $dev ""] [$self Listed $dev]
    }

    method OwnTrusts {} {
        set out {}
        catch { set out [[$client omemo handle] TrustsOf [$client bare]] }
        return $out
    }

    # Our other devices whose signature this tier takes, the open one's
    # aside: those the user verified, or on the secret tier compared
    # (pte_seal OwnDeviceMeets).
    method VerifiedOwn {} {
        set out {}
        catch {
            set h [$client omemo handle]
            dict for {dev t} [$h TrustsOf [$client bare]] {
                if {$dev eq "" || [lindex $t 0] ne "trusted"
                        || ($Signer eq "compared" && ![$h OwnCompared $dev])} continue
                lappend out $dev
            }
        }
        return $out
    }

    method ready {} { expr {$State eq "ready" || $State eq "local"} }

    # 1 when this session's read is in and the store is on the node (not
    # local).
    method live {} { expr {$State eq "ready"} }

    # Whether this session's read left KEY unknown here: its bucket on the
    # node could not be opened (not sealed to this device yet, its signer's
    # key not in, or an own device not verified here signed it) or not
    # fetched (failed). One whose signer is gone from our device list (or
    # names none) is absent: nobody would ever put it right, and an owner
    # would wait for good (ForgetGoneSigners has the same rule). The node may hold an entry
    # of KEY this device has not seen. With $unverified 0 a bucket left out
    # for its unverified signer does not count: what it holds is never
    # taken here anyway (privacy.tcl, which would otherwise wait for good
    # on a device the user never verifies).
    method blocked {key {unverified 1}} {
        if {$ReadFailed} { return 1 }
        set bid [BidOf tacky $key]
        expr {[dict exists $UnreadBids $bid] || [dict exists $FailedBids $bid]
              || ($unverified && [dict exists $Unverified $bid] && [$self Listed [dict get $Unverified $bid]])}
    }

    # Whether $dev is on our published device list, as far as known here.
    method Listed {dev} {
        if {![string is entier -strict $dev]} { return 0 }
        if {[catch {$client omemo handle} h] || $h eq ""} { return 1 }
        $h mayBeOwn $dev
    }

    # The device an item says signed it, "" for none.
    method SignerOf {itemNode} {
        set dev ""
        catch {
            set enc [::xmpp::client::pte::find $itemNode]
            set dev [xsearch [dict get [::xmpp::client::pte::unwrap $enc] inner] sig -get @by]
        }
        return $dev
    }

    # 1 when this session's read of the node got an error other than
    # item-not-found (the head, or every bucket): nothing of it is known.
    method failed {} { return $ReadFailed }

    method Settle {} {
        if {![$self ready]} return
        set WaitTold 0
        if {$State eq "ready"} {
            if {$Tier eq "open"} { $client emit sync <Synced> }
            # A publish that fails does not keep the tier's owners from
            # hearing that the read is in.
            if {[catch {$self Flush} err]} { jlog error "sync: the $Tier tier did not publish: $err" }
        }
        $client bus publish sync:<Settled> -tier $Tier -state $State
    }

    # The text of a sealed item of the node, or an error: errorcode
    # {TACKY_PTE_SEAL UNREADABLE} counts it for a re-read.
    method Open {itemNode} {
        set id [xsearch $itemNode -get @id]
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc eq ""} { error "not sealed" }
        # Told by the signer's name alone, its key asked of nobody: not this
        # device, and not one the user verified, which has a key here.
        if {$Signer ne "usable" && [set by [$self SignerOf $itemNode]] ne "" && $by ne [$self Dev]
                && $by ni [$self VerifiedOwn]} {
            return -code error -errorcode {TACKY_PTE_SEAL UNVERIFIED} \
                "signed by a device of ours the user has not verified"
        }
        if {$Signer eq "usable"} {
            lassign [$client pte_seal openPte $Node $id $enc] ts text
        } else {
            set sealed [$client pte_seal pteEnvelope $enc]
            set ts [::xmpp::client::pte_seal::stampOf $sealed]
            set text [$client pte_seal openSealed [list $Node $id] $ts $sealed $Signer]
        }
        $self Saw $ts
        # A seal stamp past what the clock follows (Saw: half GC_SKEW_US
        # past now) is not believed either, so "a device that opened an
        # item seals later" holds for every stamp believed: what the item
        # brings counts as carried now, and it forgets nothing (Merge).
        if {![string is entier -strict $ts]
                || $ts > [tacky::clock microseconds] + $GC_SKEW_US / 2} {
            set OpenedTs far
        } else {
            set OpenedTs $ts
        }
        return $text
    }

    # An answer of the read $serial handed to NEXT once the keys of the
    # devices of ours that signed what it holds are in, or could not be had
    # (omemo OwnKeys). At a sign-in an item was judged before its signer's
    # key came: unreadable, so the whole tier was read, and read again for
    # every key that did come. Not on a tier only a verified device signs: a
    # device whose key is not here is none (Open).
    method SignersIn {serial next stanza} {
        if {$serial != $ReadSerial} return
        set devs {}
        if {$Signer eq "usable" && [xsearch $stanza -get @type] ne "error"} {
            foreach itemNode [xsearch $stanza pubsub items item] {
                set dev [$self SignerOf $itemNode]
                if {[string is entier -strict $dev] && $dev ni $devs} { lappend devs $dev }
            }
        }
        if {[llength $devs] && ![catch {$client omemo handle} h] && $h ne ""} {
            $h OwnKeys $devs [list {*}$next $stanza]
        } else {
            {*}$next $stanza
        }
    }

    method OnHeadRead {serial stanza} {
        if {$serial != $ReadSerial} return
        set remote {}
        if {[xsearch $stanza -get @type] eq "error"} {
            set cond [::xmpp::client::pte_seal::errorCondition $stanza]
            if {$cond ni {item-not-found}} {
                jlog inform "sync: the store could not be read: $cond"
                if {$cond in {feature-not-implemented service-unavailable}} {
                    set State local
                    $self Settle
                    return
                }
                set ReadFailed 1
            }
        } else {
            set sawHead 0
            xsearch $stanza pubsub items item -script itemNode {
                if {[xsearch $itemNode -get @id] ne "head"} continue
                set sawHead 1
                if {[catch {ParseHead [$self Open $itemNode]} remote opts]} {
                    $self Unopened $opts $remote "the store's head" head $itemNode
                    set remote {}
                }
            }
        }
        # A node there with no head (its writer stopped between a bucket and
        # the head): no head to go by either.
        set headless [expr {[xsearch $stanza -get @type] ne "error" && !$sawHead}]
        # An unverified head counts as absent.
        set HeadUnverified [dict exists $Unverified head]
        if {$HeadUnread || $headless || $HeadUnverified} {
            # No head to go by: every bucket of the node, at once.
            $self FetchNode
            return
        }
        $self MergeHead $remote 1
        # What the node holds that this device has not read.
        set want {}
        dict for {bid l} $remote {
            # A line with no digest (an unverified bucket a head put up
            # over an unverified one names, ReadDone) is always read.
            if {[dict get $l sha] eq "" || [dict getdef $Seen $bid ""] ne [dict get $l sha]} { lappend want $bid }
        }
        foreach bid $Again {
            if {$bid ni $want} { lappend want $bid }
        }
        set Fetching $want
        if {![llength $want]} {
            $self ReadDone
            return
        }
        if {[llength $want] > $FETCH_BATCH && $ReadTries < 2 && [$self OneAnswer $remote]} {
            $self FetchNode
            return
        }
        for {set i 0} {$i < [llength $want]} {incr i $FETCH_BATCH} {
            set ids [lrange $want $i [expr {$i + $FETCH_BATCH - 1}]]
            $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
                j items -node $Node { foreach id $ids { j item -id $id } }
            }] -command [mymethod SignersIn $serial [mymethod OnBucketsRead $serial $ids]]
        }
    }

    # The whole node in one request.
    method FetchNode {} {
        set Fetching [list *]
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $Node
        }] -command [mymethod SignersIn $ReadSerial [mymethod OnBucketsRead $ReadSerial [list *]]]
    }

    # Whether the buckets the head LINES name surely fit one stanza (1 MiB,
    # tacky-core MAX_STANZA_BYTES), sealed and with a key for each of our
    # devices in every one. A device that has none of them then reads the
    # node at once rather than FETCH_BATCH at a time: Prosody scans a node's
    # list for each id it is asked for, a second for a store of 64 buckets
    # and a tenth of that for all of them.
    method OneAnswer {lines} {
        set devs 8
        catch { incr devs [llength [[$client omemo handle] trust_list -jid [$client bare]]] }
        set bytes 0
        dict for {bid l} $lines {
            # An unverified bucket's line says nothing of its size.
            set size [expr {[dict get $l sha] eq "" ? 4096 : [dict get $l size]}]
            incr bytes [expr {$size * 4 / 3 + 800 + 150 * $devs}]
        }
        expr {$bytes <= $::tacky_sync::ONE_ANSWER_BYTES}
    }

    method Unopened {opts why what bid itemNode} {
        set code [lindex [dict getdef $opts -errorcode {}] 1]
        if {$code eq "REFUSED" || ($code eq "UNVERIFIED" && $Signer ne "usable")} {
            # Never merged; counts as absent (TakeBucket, OnHeadRead).
            dict set Unverified $bid [$self SignerOf $itemNode]
            dict set Judged $bid [list $code [$self JudgedBy [$self OwnTrusts] [dict get $Unverified $bid] $code]]
            # Not waiting to be sealed to us any more: nothing held back.
            if {$bid eq "head"} { set HeadUnread 0 } else { dict unset UnreadBids $bid }
            $self Readable $bid
            if {$code eq "REFUSED"} {
                jlog inform "sync: $what was refused: $why"
            } else {
                jlog debug "sync: $what of the $Tier tier was signed by a device of ours not verified here: left out"
            }
            return
        }
        if {$code in {UNREADABLE UNVERIFIED}} {
            if {$bid eq "head"} { set HeadUnread 1 } else { dict set UnreadBids $bid 1 }
            if {![dict exists $UnreadSince $bid]} {
                dict set UnreadSince $bid [tacky::clock milliseconds]
                $self SaveState
            }
            jlog debug "sync: $what is not readable here yet: $why"
        } else {
            jlog inform "sync: $what was refused: $why"
        }
    }

    method OnBucketsRead {serial ids stanza} {
        if {$serial != $ReadSerial} return
        if {[xsearch $stanza -get @type] ne "error"} {
            xsearch $stanza pubsub items item -script itemNode {
                if {[xsearch $itemNode -get @id] ne "head"} { $self TakeBucket $itemNode 1 }
            }
        } elseif {[::xmpp::client::pte_seal::errorCondition $stanza] ne "item-not-found"} {
            foreach id $ids {
                if {$id eq "*"} { set ReadFailed 1 } else { dict set FailedBids $id 1 }
            }
        }
        foreach id $ids {
            set Fetching [lsearch -all -inline -not -exact $Fetching $id]
        }
        if {![llength $Fetching]} { $self ReadDone }
    }

    method ReadDone {} {
        if {$State ne "reading"} return
        tacky::clock after cancel $ReadToken
        set ReadToken ""
        # The next read of the session has its own tries.
        set ReadTries 0
        if {$HeadUnverified && $SessionRead} {
            # The head on the node is not one to go by: ours goes up over
            # it, naming the unverified buckets left there with no digest
            # (a device that can read them fetches them).
            dict for {bid l} $UnverifiedLines {
                set line [dict create ts [dict get $l ts] dev [dict get $l dev] sha "" size 0]
                if {[Newer $line [dict getdef $Head $bid ""]]} { dict set Head $bid $line }
            }
            if {[dict size $Head]} {
                set HeadDirty 1
                $self SaveState
            }
        }
        # The grace of an item this read did not find unreadable is over
        # (it opened, or is gone); not after a failed read, which knows
        # nothing of what it could not fetch.
        if {!$ReadFailed} {
            dict for {bid since} $UnreadSince {
                if {$bid eq "head" ? $HeadUnread
                        : ([dict exists $UnreadBids $bid] || [dict exists $FailedBids $bid])} continue
                $self Readable $bid
            }
        }
        set State ready
        $self Settle
        if {$RereadWanted} {
            set RereadWanted 0
            if {([dict size $UnreadBids] || $HeadUnread || [dict size $Unverified])
                    && ($RereadOver || [$self Rejudge])} {
                set RereadWanted 1
                set RereadToken [tacky::clock after idle [mymethod Reread]]
            } else {
                # Nothing to write over: not kept for a later one.
                set RereadOver 0
            }
        }
    }

    # A bucket item from the node (a read: $atRead 1, or an event) merged in.
    method TakeBucket {itemNode {atRead 0}} {
        set bid [xsearch $itemNode -get @id]
        if {![IsBid $bid]} return
        if {[catch {$self Open $itemNode} xml opts]} {
            $self Unopened $opts $xml "bucket $bid" $bid $itemNode
            if {[dict exists $Unverified $bid]} {
                $self TookUnverified $bid $itemNode $atRead
                return
            }
            if {[dict exists $UnreadBids $bid]} { dict set UnreadBids $bid [$self SignerOf $itemNode] }
            return
        }
        dict unset UnreadBids $bid
        $self Readable $bid
        dict unset FailedBids $bid
        # Another device's copy that counts stands there now. Not our own:
        # what the item it went up over held is still not known here. Nor is
        # it with another's, which may have gone up over that item too: no
        # copy of ours after it carries a gc either (MarkOver).
        if {[dict exists $Unverified $bid] && [$self SignerOf $itemNode] ne [$self Dev]} {
            dict unset Unverified $bid
            $self MarkOver $bid
        }
        if {[catch {ParseBucket $xml $bid} remote]} {
            jlog inform "sync: bucket $bid was not read: $remote"
            return
        }
        dict set Seen $bid [Sha $xml]
        set farAhead [$self Merge $bid $remote $OpenedTs]
        # An entry left out for a stamp too far ahead (ParseBucket), or a
        # copy sealed too far ahead that this device holds more of than
        # (Merge): at a session's read our copy goes up over the node's;
        # never on an event, so a device that keeps putting it back and
        # this one do not take turns (Merge).
        if {([llength [dict get $remote far]] || $farAhead) && $atRead && $SessionRead} {
            dict set Dirty $bid 1
            $self SaveBucket $bid
        }
    }

    # A bucket signed by a device of ours not verified here, or refused: at a session's
    # read, one this device holds entries for goes up over it at once (no
    # grace: it is not waiting to be sealed to us); otherwise it stays, and
    # its line is kept for a head put up over an unverified one.
    method TookUnverified {bid itemNode atRead} {
        if {!$atRead || !$SessionRead} return
        if {[dict exists $Buckets $bid] && [dict size [dict get $Buckets $bid entries]]} {
            dict set Dirty $bid 1
            $self SaveBucket $bid
            return
        }
        catch {
            set sealed [$client pte_seal pteEnvelope [::xmpp::client::pte::find $itemNode]]
            set ts [::xmpp::client::pte_seal::stampOf $sealed]
            set dev [xsearch $sealed sig -get @by]
            if {[string is entier -strict $ts] && [string is entier -strict $dev] && ![TooFar $ts]} {
                dict set UnverifiedLines $bid [dict create ts $ts dev [DevOf $dev]]
            }
        }
    }

    # The node's head lines merged with ours (the newer per bucket); 1
    # when ours is ahead of the node's somewhere.
    # A line stamped too far ahead (ParseHead) is not believed: its stamp
    # moves no clock and wins over no line; a bucket we hold no line for
    # gets it stamped now, so our head still names that bucket. At a
    # session's read ($atRead 1) our head goes up over the node's.
    method MergeHead {remote {atRead 0}} {
        set ahead 0
        dict for {bid l} $remote {
            if {[dict exists $l far]} {
                if {$atRead && $SessionRead} { set ahead 1 }
                if {![dict exists $Head $bid]} {
                    # A line of our making: the node's digest, size and
                    # device, our now.
                    dict set Head $bid [dict replace [dict remove $l far] ts [tacky::clock microseconds]]
                }
                continue
            }
            $self Saw [dict get $l ts]
            if {[Newer $l [dict getdef $Head $bid ""]]} { dict set Head $bid $l }
        }
        dict for {bid l} $Head {
            if {[Newer $l [dict getdef $remote $bid ""]]} { set ahead 1 }
        }
        if {$ahead} { set HeadDirty 1 }
        $self SaveState
        return $ahead
    }

    # $remote's entries, of an item sealed at $stamp ("" for unknown, `far`
    # for one too far ahead: carried as of now, forgetting nothing and
    # moving no gcat), into bucket $bid here; a bucket this device holds
    # more of goes up again (after the jitter), except over a `far` copy:
    # then 1 is returned and the caller puts it up only at a session's
    # read (TakeBucket), since its device, its clock ahead, forgets
    # nothing of ours and the two would take turns.
    method Merge {bid remote {stamp ""}} {
        set here [dict getdef $Buckets $bid [dict create entries {} gc 0]]
        set entries [dict get $here entries]
        set rentries [dict get $remote entries]
        set rgc [Horizon [dict get $remote gc]]
        set lgc [Horizon [dict get $here gc]]
        set changed {}
        set dropped {}
        set ahead 0
        dict for {k e} $rentries {
            $self Saw [dict get $e ts]
            set mine [dict getdef $entries $k ""]
            if {[Stale $e $mine $rgc $lgc $stamp [dict getdef $here gcat 0]]} {
                set ahead 1
                continue
            }
            if {[Newer $e $mine]} {
                dict set e up [expr {$stamp eq "" ? 0 : $stamp eq "far" ? [tacky::clock microseconds] : $stamp}]
                dict set entries $k $e
                if {$mine eq "" ? ![dict get $e del] : 1} { lappend changed $k }
            } elseif {$mine ne "" && [Newer $mine $e]} {
                set ahead 1
            }
        }
        dict for {k e} $entries {
            if {[dict exists $rentries $k]} continue
            # Left out for a stamp too far ahead: ours stays, and is no
            # reason to publish (TakeBucket).
            if {$k in [dict getdef $remote far {}]} continue
            # Gone from the node below its horizon: deleted and forgotten
            # there, unless it was written here and never went up, or the
            # copy is older than what carried it here.
            if {[dict get $e ts] < $rgc && [Forgets $e $stamp]} {
                if {![dict get $e del]} { lappend dropped $k $e }
                dict unset entries $k
                continue
            }
            set ahead 1
        }
        set gc [expr {max($lgc, $rgc)}]
        set gcat [dict getdef $here gcat 0]
        if {$rgc > $lgc && $stamp ne "far"} { set gcat [expr {$stamp eq "" ? $Hlc : $stamp}] }
        # An emptied bucket keeps its horizon here (Stale).
        if {[dict size $entries] || $gc > 0} {
            dict set Buckets $bid [dict create entries $entries gc $gc gcat $gcat]
        } else {
            dict unset Buckets $bid
        }
        set farAhead 0
        if {$ahead && $stamp eq "far"} {
            set farAhead 1
        } elseif {$ahead} {
            dict set Dirty $bid 1
            $self ScheduleMerge
        } elseif {![dict exists $InFlight $bid]} {
            dict unset Dirty $bid
        }
        $self SaveBucket $bid
        foreach k $changed {
            set e [dict get $entries $k]
            lassign [split $k \x00] ns key
            $self Tell $ns $key $e 1
        }
        # Dropped by the horizon: deleted on the account's other devices.
        foreach {k e} $dropped {
            lassign [split $k \x00] ns key
            $self Tell $ns $key [dict replace $e value "" del 1] 1
        }
        return $farAhead
    }

    # 1 when remote entry $e, of a copy whose horizon is $rgc sealed at
    # $stamp ("" unknown), is one this device deleted and forgot: it holds
    # none ($mine ""), $e is below its own horizon $lgc, the copy's
    # horizon is behind that, and the copy was sealed at or before the
    # moment that horizon moved here ($gcat): an older item served again.
    # A copy sealed since, with no gc or an older one, is a device's that
    # has not read ours (one published over an item it could not read
    # carries no gc): its entries are taken, so an old list's element it
    # moved in at its old stamp is not lost. Not taken nor told; this
    # device's copy, without it, goes up (since 1.4.0). A copy whose gc is
    # ours holds a key live only if it never saw that key's tombstone,
    # which no honest copy at that horizon lacks.
    proc Stale {e mine rgc lgc stamp gcat} {
        if {$mine ne "" || $rgc >= $lgc || [dict get $e ts] >= $lgc} { return 0 }
        # A seal stamp too far ahead says nothing of when it was sealed:
        # such a copy may be an old one, and an entry it alone holds below
        # our horizon is not taken back.
        expr {$stamp eq "" || $stamp eq "far" || $stamp <= $gcat}
    }

    # 1 when a copy sealed at $stamp ("" unknown) that lacks local entry
    # $e below its horizon speaks for $e's deletion: $e went up (u 0) and
    # the copy was sealed after the item that carried $e here (`up`).
    # Every device that opened that item seals later (its clock takes the
    # stamp of each item it opens), so a copy descending from it is newer;
    # an older item served again, or the copy of a device that had not
    # seen $e, is not, whatever $e's own stamp (an old list's element
    # moved in at its list's stamp, since 1.4.0).
    proc Forgets {e stamp} {
        if {[dict getdef $e u 0] || $stamp eq "far"} { return 0 }
        if {$stamp eq ""} { return 1 }
        expr {$stamp > [dict getdef $e up 0]}
    }

    # A bucket's gc as believed here: at most now less GC_US, give or take
    # GC_SKEW_US. A later one was set by a device whose clock is ahead and
    # would drop what others wrote since.
    proc Horizon {gc} {
        set most [expr {[tacky::clock microseconds] - $GC_US + $GC_SKEW_US}]
        expr {$gc > $most ? $most : $gc}
    }

    # A change told: a host's to the host (open tier), libtacky's own
    # (`tacky`) to its watchers alone.
    method Tell {ns key e remote} {
        if {$ns eq "tacky"} {
            $self Notify $key $e $remote
            return
        }
        if {$Tier ne "open"} return
        $client emit sync <Changed> -ns $ns -key $key -value [dict get $e value] \
            -deleted [expr {[dict get $e del] ? 1 : 0}] -ts [dict get $e ts] -remote $remote
    }

    method OnEvent {stanza} {
        set ev [lindex [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event] 0]
        if {$ev eq ""} return
        set headSeen 0
        xsearch $ev items item -script itemNode {
            set id [xsearch $itemNode -get @id]
            if {$id eq "head"} {
                if {[catch {ParseHead [$self Open $itemNode]} remote opts]} {
                    $self Unopened $opts $remote "the store's head" head $itemNode
                    continue
                }
                set headSeen 1
                set HeadUnread 0
                dict unset Unverified head
                $self Readable head
                if {[$self MergeHead $remote]} { $self ScheduleHead }
                # A bucket the head names that no event brought.
                set want {}
                dict for {bid l} $remote {
                    if {[dict getdef $Seen $bid ""] ne [dict get $l sha]
                            && [dict get $l dev] != [$self Dev]} { lappend want $bid }
                }
                if {[llength $want] && $State eq "ready"} {
                    $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
                        j items -node $Node { foreach id [lrange $want 0 7] { j item -id $id } }
                    }] -command [mymethod OnBucketsLate $ReadSerial]
                }
            } else {
                $self TakeBucket $itemNode
            }
        }
        # Another device's copy may leave nothing here to go up (Merge).
        [$self tier open] OldRun
    }

    method OnBucketsLate {serial stanza} {
        if {$serial != $ReadSerial || [xsearch $stanza -get @type] eq "error"} return
        xsearch $stanza pubsub items item -script itemNode { $self TakeBucket $itemNode }
        [$self tier open] OldRun
    }

    # -- writing -----------------------------------------------------------

    # Entry $e for (ns, key) here when it beats what is held; 1 if it did.
    method Write {ns key e} {
        set bid [BidOf $ns $key]
        set k [EKey $ns $key]
        set b [dict getdef $Buckets $bid [dict create entries {} gc 0]]
        set mine [dict getdef [dict get $b entries] $k ""]
        if {![Newer $e $mine]} { return 0 }
        # A write since the heal is no healed entry an owner may lower.
        dict unset HealedOwn $k
        # The limits, before anything changes.
        lassign [$self Totals] n bytes
        set add [EntrySize $k $e]
        if {$mine eq ""} { incr n } else { incr bytes -[EntrySize $k $mine] }
        lassign [$self Limits] maxEntries maxBytes maxBucket
        if {$n > $maxEntries || $bytes + $add > $maxBytes} {
            return -code error -errorcode {TACKY SYNC FULL} \
                "sync: the store would hold more than $maxEntries entries or $maxBytes bytes"
        }
        set old [dict getdef $Buckets $bid ""]
        dict set b entries $k $e
        dict set Buckets $bid $b
        if {[string length [encoding convertto utf-8 [$self BucketXml $bid]]] > $maxBucket} {
            if {$old eq ""} { dict unset Buckets $bid } else { dict set Buckets $bid $old }
            return -code error -errorcode {TACKY SYNC FULL} \
                "sync: the key's bucket would pass $maxBucket bytes"
        }
        dict set Dirty $bid 1
        $self SaveBucket $bid
        $self SaveState
        $self SchedulePublish
        return 1
    }

    method Args {verb args} {
        set ns [dict getdef $args -ns ""]
        set key [dict getdef $args -key ""]
        if {![ValidNs $ns 1]} {
            return -code error -errorcode {TACKY SYNC BAD_NS} \
                "sync $verb: -ns must be `shared` or a name of \[a-z0-9.-\], at most 64, not `tacky`"
        }
        if {![ValidKey $key]} {
            return -code error -errorcode {TACKY SYNC BAD_KEY} \
                "sync $verb: -key must be 1 to 1024 bytes without control characters"
        }
        list $ns $key
    }

    proc View {ns key e} {
        if {$e eq ""} {
            return [dict create ns $ns key $key value "" exists 0 deleted 0 ts 0 dev 0]
        }
        set del [dict get $e del]
        dict create ns $ns key $key value [dict get $e value] exists [expr {!$del}] \
            deleted $del ts [dict get $e ts] dev [dict get $e dev]
    }

    tackymethod set {args} {
        lassign [$self Args set {*}$args] ns key
        set value [dict getdef $args -value ""]
        if {![ValidValue $value]} {
            return -code error -errorcode {TACKY SYNC BAD_VALUE} \
                "sync set: -value must be at most 16384 bytes of text XML 1.0 can carry"
        }
        set cur [$self raw $ns $key]
        if {$cur ne "" && ![dict get $cur del] && [dict get $cur value] eq $value} {
            return [dict replace [View $ns $key $cur] written 1]
        }
        if {[Unseen set $args $cur]} { return [dict replace [View $ns $key $cur] written 0] }
        set e [dict create value $value ts [$self Stamp $ns $key] dev [$self Dev] del 0 u 1]
        $self Write $ns $key $e
        $self Tell $ns $key $e 0
        dict replace [View $ns $key $e] written 1
    }

    # Whether the entry CUR is newer than the one the host says it built its
    # write on (-seen, its `ts`, 0 for none): then nothing is written, and it
    # is answered with CUR, `written` 0. A deleted one counts. Two devices
    # may give one stamp (Stamp, over an entry ahead of both clocks): with
    # -seen_dev, the `dev` that entry had, another device's of the same
    # stamp is not the one seen.
    proc Unseen {verb given cur} {
        if {![dict exists $given -seen]} { return 0 }
        set seen [dict get $given -seen]
        if {![string is entier -strict $seen] || $seen < 0} {
            return -code error -level 2 -errorcode {TACKY SYNC BAD_TS} "sync $verb: -seen is the ts of an entry, or 0"
        }
        if {$cur eq ""} { return 0 }
        if {[dict exists $given -seen_dev]} {
            set dev [dict get $given -seen_dev]
            if {![string is entier -strict $dev] || $dev < 0} {
                return -code error -level 2 -errorcode {TACKY SYNC BAD_TS} "sync $verb: -seen_dev is the dev of an entry"
            }
            if {[dict get $cur ts] == $seen && [dict get $cur dev] != $dev} { return 1 }
        }
        expr {[dict get $cur ts] > $seen}
    }

    tackymethod get {args} {
        lassign [$self Args get {*}$args] ns key
        View $ns $key [$self raw $ns $key]
    }

    tackymethod delete {args} {
        lassign [$self Args delete {*}$args] ns key
        set cur [$self raw $ns $key]
        if {$cur eq "" || [dict get $cur del]} { return [dict replace [View $ns $key $cur] written 1] }
        if {[Unseen delete $args $cur]} { return [dict replace [View $ns $key $cur] written 0] }
        set e [dict create value "" ts [$self Stamp $ns $key] dev [$self Dev] del 1 u 1]
        $self Write $ns $key $e
        $self Tell $ns $key $e 0
        dict replace [View $ns $key $e] written 1
    }

    tackymethod list {args} {
        set ns [dict getdef $args -ns ""]
        if {![ValidNs $ns 1]} {
            return -code error -errorcode {TACKY SYNC BAD_NS} "sync list: -ns is not a namespace a host may use"
        }
        set prefix [dict getdef $args -prefix ""]
        set after [dict getdef $args -after ""]
        set max [dict getdef $args -max 100]
        if {![string is entier -strict $max] || $max < 1} { set max 100 }
        if {$max > 500} { set max 500 }
        set withDeleted [expr {[dict getdef $args -deleted 0] in {1 true}}]
        set rows {}
        dict for {bid b} $Buckets {
            dict for {k e} [dict get $b entries] {
                lassign [split $k \x00] kns key
                if {$kns ne $ns} continue
                if {$prefix ne "" && [string first $prefix $key] != 0} continue
                if {[dict get $e del] && !$withDeleted} continue
                lappend rows [list [encoding convertto utf-8 $key] $key $e]
            }
        }
        set rows [lsort -index 0 $rows]
        set afterB [encoding convertto utf-8 $after]
        set out {}
        set more 0
        foreach r $rows {
            if {$after ne "" && [string compare [lindex $r 0] $afterB] <= 0} continue
            if {[llength $out] >= $max} { set more 1; break }
            lappend out [View $ns [lindex $r 1] [lindex $r 2]]
        }
        set last [if {[llength $out]} {dict get [lindex $out end] key}]
        dict create entries $out more $more last $last
    }

    tackymethod status {args} {
        lassign [$self Totals] n bytes
        lassign [$self Limits] maxEntries maxBytes
        dict create state $State entries $n bytes $bytes max_entries $maxEntries \
            max_bytes $maxBytes pending [dict size $Dirty]
    }

    # -- internal ------------------------------------------------------------

    method raw {ns key} {
        set bid [BidOf $ns $key]
        if {![dict exists $Buckets $bid]} { return "" }
        dict getdef [dict get $Buckets $bid entries] [EKey $ns $key] ""
    }

    method put {ns key value ts {dev 0} {del 0}} {
        if {![ValidNs $ns 0] || ![ValidKey $key] || ![ValidValue $value]} {
            error "sync put: not an entry the store takes: $ns $key"
        }
        if {[TooFar $ts]} { set ts [$self Stamp $ns $key] }
        $self Saw $ts
        set e [dict create value $value ts $ts dev $dev del $del u 1]
        if {![$self Write $ns $key $e]} { return 0 }
        $self Tell $ns $key $e 0
        return 1
    }

    # -- libtacky's own entries (space `tacky`; the header's owner API) ------

    proc OwnKey {verb key} {
        if {![ValidKey $key]} {
            return -code error -level 2 -errorcode {TACKY SYNC BAD_KEY} \
                "sync $verb: the key must be 1 to 1024 bytes without control characters"
        }
    }

    proc OwnTs {verb ts} {
        if {$ts ne "" && (![string is entier -strict $ts] || $ts <= 0)} {
            return -code error -level 2 -errorcode {TACKY SYNC BAD_TS} "sync $verb: a stamp is a positive integer"
        }
    }

    proc HasPrefix {key prefix} {
        expr {[string range $key 0 [string length $prefix]-1] eq $prefix}
    }

    proc Entry {e} {
        if {$e eq ""} { return "" }
        dict create value [dict get $e value] ts [dict get $e ts] dev [dict get $e dev] del [dict get $e del]
    }

    method own_set {key value {ts ""}} {
        OwnKey own_set $key
        OwnTs own_set $ts
        if {![ValidValue $value]} {
            return -code error -errorcode {TACKY SYNC BAD_VALUE} \
                "sync own_set: the value must be at most 16384 bytes of text XML 1.0 can carry"
        }
        set cur [$self raw tacky $key]
        if {$cur ne "" && ![dict get $cur del] && [dict get $cur value] eq $value} { return 0 }
        if {$ts eq "" || [TooFar $ts]} { set ts [$self Stamp tacky $key] } else { $self Saw $ts }
        set e [dict create value $value ts $ts dev [$self Dev] del 0 u 1]
        try {
            set wrote [$self Write tacky $key $e]
        } trap {TACKY SYNC FULL} {msg opts} {
            dict set OwnRefused $key 1
            return -options $opts $msg
        }
        dict unset OwnRefused $key
        if {!$wrote} { return 0 }
        if {[HasPrefix $key unread/]} { set MarkOwed 1 }
        $self Tell tacky $key $e 0
        return 1
    }

    method own_delete {key {ts ""}} {
        OwnKey own_delete $key
        OwnTs own_delete $ts
        set cur [$self raw tacky $key]
        if {$cur eq "" || [dict get $cur del]} { return 0 }
        if {$ts eq "" || [TooFar $ts]} { set ts [$self Stamp tacky $key] } else { $self Saw $ts }
        set e [dict create value "" ts $ts dev [$self Dev] del 1 u 1]
        if {![$self Write tacky $key $e]} { return 0 }
        if {[HasPrefix $key unread/]} { set MarkOwed 1 }
        $self Tell tacky $key $e 0
        return 1
    }

    method own_get {key} { Entry [$self raw tacky $key] }

    # The owner's word on one of its entries this device wrote that was
    # kept stamped too far ahead (a store of before 1.4.0): stamp it $ts
    # (lower than its own) rather than now (HealEntries), so a real entry
    # of another device since wins over it; for what grants trust, where
    # in doubt a refusal stands. 1 when lowered. The entry is not told:
    # its value is unchanged.
    method own_lower {key ts} {
        set k [EKey tacky $key]
        set e [$self raw tacky $key]
        if {$e eq "" || $e ne "" && [dict get $e dev] != [$self Dev]} { return 0 }
        if {![TooFar [dict get $e ts]] && ![dict exists $HealedOwn $k]} { return 0 }
        if {[dict get $e ts] <= $ts} { return 0 }
        dict unset HealedOwn $k
        set bid [BidOf tacky $key]
        dict set Buckets $bid entries $k [dict replace $e ts $ts u 0]
        $self SaveBucket $bid
        return 1
    }

    method own_list {prefix args} {
        set withDeleted [expr {[dict getdef $args -deleted 0] in {1 true}}]
        set rows {}
        dict for {bid b} $Buckets {
            dict for {k e} [dict get $b entries] {
                lassign [split $k \x00] kns key
                if {$kns ne "tacky" || ![HasPrefix $key $prefix]} continue
                if {[dict get $e del] && !$withDeleted} continue
                lappend rows [list [encoding convertto utf-8 $key] $key [Entry $e]]
            }
        }
        set out {}
        foreach r [lsort -index 0 $rows] { lappend out [lindex $r 1] [lindex $r 2] }
        return $out
    }

    method watch {prefix cmd} {
        lappend Watches [list $prefix $cmd]
        return
    }

    # CMD, watching any prefix, gone (an owner taken down: openpgp.tcl).
    method unwatch {cmd} {
        set Watches [lmap w $Watches { if {[lindex $w 1] eq $cmd} continue; set w }]
    }

    method Notify {key e remote} {
        set entry [Entry $e]
        foreach w $Watches {
            lassign $w prefix cmd
            if {![HasPrefix $key $prefix]} continue
            if {[catch {{*}$cmd $key $entry $remote} err]} {
                jlog inform "sync: the $Tier tier's watcher of $prefix failed on $key: $err"
            }
        }
    }

    # -- publishing ----------------------------------------------------------

    method SchedulePublish {} {
        if {$State ne "ready"} {
            $self Waiting
            return
        }
        if {$PublishToken eq ""} {
            set PublishToken [tacky::clock after $::tacky_sync::PUBLISH_MS [mymethod Flush]]
        }
    }

    # A refused publish tried again: the bucket or the head is still dirty,
    # and Flush sends every dirty bucket, else the head.
    method ScheduleRetry {} {
        if {$RetryToken ne "" || $State ne "ready"} return
        set RetryMs [expr {$RetryMs == 0 ? $::tacky_sync::RETRY_FIRST_MS
            : min($RetryMs * 2, $::tacky_sync::RETRY_MAX_MS)}]
        set RetryToken [tacky::clock after $RetryMs [mymethod OnRetry]]
    }

    method OnRetry {} {
        set RetryToken ""
        $self Flush
    }

    method ScheduleMerge {} {
        if {$MergeToken ne "" || $State ne "ready"} return
        lassign $::tacky_sync::MERGE_JITTER_MS lo hi
        set ms [expr {$lo + int(rand() * ($hi - $lo + 1))}]
        set MergeToken [tacky::clock after $ms [mymethod Flush]]
    }

    method ScheduleHead {} {
        if {$HeadToken ne "" || $State ne "ready"} return
        lassign $::tacky_sync::MERGE_JITTER_MS lo hi
        set ms [expr {$lo + int(rand() * ($hi - $lo + 1))}]
        set HeadToken [tacky::clock after $ms [mymethod PublishHead]]
    }

    # Every bucket changed here goes up, then the head.
    method Flush {} {
        tacky::clock after cancel $PublishToken
        tacky::clock after cancel $MergeToken
        set PublishToken ""
        set MergeToken ""
        if {$State ne "ready"} return
        set any 0
        $self ForgetGoneSigners
        foreach bid [lsort [dict keys $Dirty]] {
            if {[dict exists $InFlight $bid] || [dict exists $UnreadBids $bid]} continue
            $self PublishBucket $bid
            set any 1
        }
        if {!$any && $HeadDirty && ![dict size $InFlight]} { $self PublishHead }
    }

    # A bucket not readable here whose signer is no device of ours any more
    # (gone from our device list: nobody is left to seal it again for us)
    # no longer holds our changes back: they go up over it, and what only
    # that device knew is lost, as the mute list's rule has it.
    method ForgetGoneSigners {} {
        # Past the grace, nothing unreadable holds this device back.
        set now [tacky::clock milliseconds]
        set next ""
        dict for {bid since} $UnreadSince {
            # Only what this session found unreadable (a failed read's
            # keep their stamps for a later one).
            if {$bid eq "head" ? !$HeadUnread : ![dict exists $UnreadBids $bid]} continue
            # A stamp ahead of now (the clock was set back) counts as now.
            if {$since > $now} {
                set since $now
                dict set UnreadSince $bid $now
                $self SaveState
            }
            set left [expr {$since + $::tacky_sync::UNREAD_GRACE_MS - $now}]
            if {$left <= 0} {
                if {$bid eq "head"} {
                    set HeadUnread 0
                } else {
                    dict unset UnreadBids $bid
                    $self MarkOver $bid
                }
                $self Readable $bid
                jlog inform "sync: $bid is still not readable here; this device's entries go up over it"
            } elseif {$next eq "" || $left < $next} {
                set next $left
            }
        }
        if {$next ne "" && $GraceToken eq "" && ([dict size $Dirty] || ($HeadDirty && $HeadUnread))} {
            set GraceToken [tacky::clock after $next [mymethod OnGrace]]
        }
        if {![dict size $UnreadBids] || [catch {$client omemo handle} h] || $h eq ""} return
        dict for {bid signer} $UnreadBids {
            if {$signer eq "" || ![string is entier -strict $signer] || [$h mayBeOwn $signer]} continue
            jlog inform "sync: bucket $bid was sealed by a device of ours no longer listed ($signer) and is not readable here; this device's entries go up over it"
            dict unset UnreadBids $bid
            $self MarkOver $bid
            $self Readable $bid
        }
    }

    # $bid (or `head`) is not waiting on its grace any more: it opened, our
    # copy went up over it, or a read did not find it unreadable.
    method Readable {bid} {
        if {![dict exists $UnreadSince $bid]} return
        dict unset UnreadSince $bid
        $self SaveState
    }

    method OnGrace {} {
        set GraceToken ""
        $self Flush
    }

    method PublishBucket {bid} {
        if {![dict exists $Buckets $bid]} {
            # Emptied: an empty bucket item keeps its gc horizon.
            dict set Buckets $bid [dict create entries {} gc 0]
        }
        # Over a bucket signed by an own device not verified here or refused, or one
        # whose fetch failed this session: what it held is unknown, so no
        # horizon goes up (OverUnread).
        if {[dict exists $Unverified $bid] || [dict exists $FailedBids $bid] || $ReadFailed} {
            $self MarkOver $bid
        }
        if {![$self OverUnread $bid]} { $self Compact $bid }
        set xml [$self BucketXml $bid]
        set ts [$self Tick]
        # A seal that fails leaves the bucket waiting here, the others go on.
        if {[catch {$client pte_seal sealFor "the sync store" $Node $bid $ts $xml $Recipients} sealed]} {
            jlog error "sync: bucket $bid of the $Tier tier was not sealed: $sealed"
            return
        }
        if {$sealed eq ""} {
            jlog inform "sync: the $Tier tier stays on this device: nothing to seal its bucket $bid to"
            set State local
            return
        }
        set sha [Sha $xml]
        dict set InFlight $bid [dict create ts $ts sha $sha size [string length [encoding convertto utf-8 $xml]] xml $xml]
        $client pubsub publishPrivate $Node [j item -id $bid { j #as-is $sealed }] \
            [::xmpp::client::pte_seal::privateOptions max] [mymethod OnPublished $bid $ReadSerial]
    }

    method OnPublished {bid serial stanza} {
        if {$serial != $ReadSerial} return
        set f [dict getdef $InFlight $bid ""]
        dict unset InFlight $bid
        if {[xsearch $stanza -get @type] eq "error"} {
            set cond [::xmpp::client::pte_seal::errorCondition $stanza]
            if {$cond in {feature-not-implemented service-unavailable}} {
                if {!$NoPepTold} { $self Failed no_pep }
                set NoPepTold 1
            } else {
                $self Failed $cond
                if {$cond ni $PUBLISH_FINAL} { $self ScheduleRetry }
            }
            return
        }
        set RetryMs 0
        if {$f eq ""} return
        # Entries that changed while it was on its way stay dirty.
        set now [$self BucketXmlIfAny $bid]
        if {$now eq [dict get $f xml]} { dict unset Dirty $bid }
        # What went up is no longer unsent.
        if {[dict exists $Buckets $bid]} {
            set b [dict get $Buckets $bid]
            set entries [dict get $b entries]
            dict for {k e} $entries {
                if {[dict get $e ts] <= [dict get $f ts]} {
                    dict set entries $k u 0
                    dict set entries $k up [expr {max([dict getdef $e up 0], [dict get $f ts])}]
                }
            }
            dict set b entries $entries
            dict set Buckets $bid $b
            if {![dict size $entries] && ![dict get $b gc]} { dict unset Buckets $bid }
        }
        dict set Seen $bid [dict get $f sha]
        dict set Head $bid [dict create ts [dict get $f ts] dev [$self Dev] sha [dict get $f sha] \
            size [dict get $f size]]
        set HeadDirty 1
        $self SaveBucket $bid
        $self SaveState
        if {[dict size $Dirty] && ![dict size $InFlight]} {
            $self SchedulePublish
        } elseif {![dict size $InFlight]} {
            $self PublishHead
        }
    }

    # A refused publish: to the host for the open tier, logged for the others.
    method Failed {reason} {
        if {$Tier eq "open"} {
            $client emit sync <Failed> -reason $reason
        } else {
            jlog inform "sync: the $Tier tier could not be published: $reason"
        }
    }

    method BucketXmlIfAny {bid} {
        if {![dict exists $Buckets $bid]} { return "" }
        set saved [dict get $Buckets $bid]
        if {![$self OverUnread $bid]} { $self Compact $bid }
        set xml [$self BucketXml $bid]
        dict set Buckets $bid $saved
        return $xml
    }

    method PublishHead {} {
        tacky::clock after cancel $HeadToken
        set HeadToken ""
        if {$State ne "ready" || !$HeadDirty} return
        # Ours waits for the end of the grace, also when no bucket does.
        if {$HeadUnread} { $self ForgetGoneSigners }
        if {$HeadUnread} return
        set xml [$self HeadXml]
        if {[catch {$client pte_seal sealFor "the sync store" $Node head [$self Tick] $xml $Recipients} sealed]} {
            jlog error "sync: the head of the $Tier tier was not sealed: $sealed"
            return
        }
        if {$sealed eq ""} return
        set HeadDirty 0
        set HeadOut 1
        $self SaveState
        $client pubsub publishPrivate $Node [j item -id head { j #as-is $sealed }] \
            [::xmpp::client::pte_seal::privateOptions max] [mymethod OnHeadPublished $ReadSerial]
    }

    method OnHeadPublished {serial stanza} {
        if {$serial == $ReadSerial} { set HeadOut 0 }
        if {[xsearch $stanza -get @type] ne "error"} {
            if {$serial == $ReadSerial} { set RetryMs 0 }
            if {$MarkOwed && [$self quiet]} {
                set MarkOwed 0
                $client message mds wakeOthers
            }
            [$self tier open] OldRun
            return
        }
        set HeadDirty 1
        $self SaveState
        set cond [::xmpp::client::pte_seal::errorCondition $stanza]
        jlog inform "sync: the store's head could not be published: $cond"
        if {$cond ni $PUBLISH_FINAL} { $self ScheduleRetry }
    }

    # 1 when nothing is waiting to go up.
    method quiet {} {
        expr {![dict size $Dirty] && ![dict size $InFlight] && !$HeadDirty && !$HeadOut}
    }
}

namespace eval ::tacky_sync {
    # The wait before a write goes up, so a burst is one publish; and the
    # random wait {least most} before a merged bucket or head goes up. A
    # test sets them short.
    variable PUBLISH_MS 500
    # How long an item of the node this device cannot open holds its
    # changes back (ForgetGoneSigners).
    variable UNREAD_GRACE_MS 120000
    variable MERGE_JITTER_MS {200 2000}
    # A bucket publish refused for a reason that may pass is tried again
    # after the first wait, doubling up to the most (OnPublished).
    variable RETRY_FIRST_MS 5000
    variable RETRY_MAX_MS 600000
    # How long a read of the store may go unanswered before it is made
    # again, and how many reads a session makes before it is taken as
    # failed (ReadOverdue).
    variable READ_WAIT_MS 30000
    # A tier estimated no larger than this is read in one answer (OneAnswer).
    variable ONE_ANSWER_BYTES 786432
    variable READ_TRIES 3
}
