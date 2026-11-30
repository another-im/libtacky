# tacky_sync - the account's sync store (https://ns.another.im/sync/0,
# docs/protocol/sync-0.md): a host's key/value entries for the account's
# own devices, sealed to them under https://ns.another.im/sealed/1
# (pte_seal.tcl) and merged per key. libtacky never reads a value.
#
# An entry is (ns, key) -> value with a stamp `ts` on a hybrid logical
# clock (microseconds: a write takes max(now, newest seen + 1)), its
# writer's OMEMO device id `dev` breaking a tie, and `del` for a tombstone.
# The newer (ts, dev) wins, a tombstone like any write, except where an
# entry written before the account's move was seen here (`pre`) meets one
# of the well-known keys it never saw: the two are merged (syncmerge.tcl,
# section 4.1 of the spec) under a fresh stamp. Entries are spread
# over 64 buckets by the first byte of SHA-256(ns 0x00 key) modulo 64, one
# item each (b00..b3f); item `head` lists each bucket's last write and the
# SHA-256 of its plaintext, so a connect reads the head and then only the
# buckets that changed (at most 8 per request). A resumed stream reads
# nothing; PEP events bring each change.
#
#   <bucket xmlns='https://ns.another.im/sync/0' id='b1c' gc='TS'>
#     <e space='NS' k='KEY' ts='TS' dev='DEV' ?del='1'? ?pre='1'?>VALUE</e> ...
#   </bucket>
#   <head xmlns='https://ns.another.im/sync/0' buckets='64'>
#     <b id='b1c' ts='TS' dev='DEV' sha='B64' size='N'/> ...
#   </head>
#
# Writes are kept here at once (module state `sync`) and published after
# PUBLISH_MS, a burst to one bucket as one publish: the bucket, then once
# the server took it the head. A bucket from the node is merged entry by
# entry; when this device then holds something the node's copy lacks it
# publishes the merged bucket after a random MERGE_JITTER_MS, which two
# devices writing one bucket at once converge through. Tombstones are
# dropped from a bucket 90 days (GC_US) before its newest entry, the
# bucket's `gc` saying up to where; an entry here older than a bucket's gc
# and absent from it is dropped, unless it was written here and never
# went up.
#
# Tacky API (docs/protocol/sync-0.md; the schema's module sync):
#   tacky sync set -acc A -ns NS -key K -value V   -> SyncEntry
#   tacky sync get -acc A -ns NS -key K            -> SyncEntry
#   tacky sync delete -acc A -ns NS -key K         -> SyncEntry
#   tacky sync list -acc A -ns NS ?-prefix P? ?-after K? ?-max N? ?-deleted B?
#       -> {entries {SyncEntry ...} more B last K}
#   tacky sync status -acc A                       -> SyncStatus
#   events <Changed> <Synced> <Failed> <Migrated>
#
# Internal (syncmigrate.tcl):
#   $client sync put NS KEY VALUE TS ?DEV? ?DEL? ?MOVE?   an entry at a given
#       stamp (the one-time move: an old item's own stamp); the newer wins
#       as from a device, but with MOVE 1 (the move's own entry, written
#       with nothing of the store in view) a well-known key merges where
#       section 4.1 says; NS may be `tacky`; -> 1 when it changed something
#       here; an error when a merge it needed could not be made
#   $client sync raw NS KEY       -> {value V ts T dev D del 0|1} or ""
#   $client sync entries NS       -> {KEY {value V ts T ...} ...} held here
#   $client sync ready            -> 1 once this session's read settled
#   $client sync verify ENTRIES CMD   read the node back and call
#       {*}CMD 1|0|again: whether every {ns key ts} is there at ts or newer;
#       `again` when one is newer but was written before the move was seen
#       and this device merged something into it that must go up first
#   $client sync whenReady CMD    CMD once this session's read settled
#   $client sync onSettle CMD     CMD at every settle, ready or local

tacky::type tacky_sync {
    option -client -readonly yes

    typevariable NODE https://ns.another.im/sync/0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable MODULE sync
    typevariable BUCKETS 64
    # The limits (docs/protocol/sync-0.md section 2).
    typevariable MAX_KEY 1024
    typevariable MAX_VALUE 16384
    typevariable MAX_BUCKET 49152
    typevariable MAX_BYTES 1048576
    typevariable MAX_ENTRIES 4096
    typevariable MAX_NS 64
    # Tombstones are kept this long before the bucket's newest entry.
    typevariable GC_US [expr {90 * 86400 * 1000000}]
    # Buckets fetched per request.
    typevariable FETCH_BATCH 8

    variable client
    # bid -> {entries {NS\0KEY {value V ts T dev D del 0|1 u 0|1 pre 0|1}} gc G}
    # (`pre`: written by a device that had not seen the account's move
    # done, section 4.1; absent in what an older build kept: 0)
    variable Buckets {}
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
    # local | offline | reading | ready
    variable State offline
    # Buckets of this read still to come back.
    variable Fetching {}
    # Items of the node not openable here (not sealed to this device yet,
    # or signed by an own device whose identity is not in yet): bid -> 1,
    # and 1 for the head. Such a bucket is not published over and the
    # head not at all until they open (a re-read when our devices change).
    variable UnreadBids {}
    variable HeadUnread 0
    # When each was found unreadable (ms; "head" for the head). Past
    # UNREAD_GRACE_MS it holds nothing back any more: the device that sealed
    # it had that long to seal it again for us, and every device keeps its
    # own entries, so a bucket gone up over one lacking them is put right
    # by that device's merge when it is back (section 4 of the spec).
    variable UnreadSince {}
    variable GraceToken ""
    variable RereadWanted 0
    variable PublishToken ""
    variable MergeToken ""
    variable HeadToken ""
    variable ReadSerial 0
    # Commands waiting for this session's read to settle.
    variable Waiting {}
    # Commands called at every settle, ready or local (onSettle).
    variable SettleHooks {}
    # 1 once a publish was refused for want of PEP this connection.
    variable NoPepTold 0
    # Buckets published and not yet answered: bid -> {ts sha size}
    variable InFlight {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NODE -own-only [mymethod OnEvent]
        $client caps addFeature $NODE+notify
        $client pte_seal resealable $NODE max usable usable
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self <Interrupted> [mymethod OnDown]
        $client bus subscribe $self omemo:<TrustList> [mymethod OnTrustList]
        $client bus subscribe $self omemo:<IdentityReady> [mymethod OnIdentity]
        $self Load
    }

    destructor {
        foreach t [list $PublishToken $MergeToken $HeadToken $GraceToken] { tacky::clock after cancel $t }
        catch {$client pubsub unhandler $NODE}
        catch {$client bus unsubscribe $self}
    }

    # -- persistence -------------------------------------------------------

    method Store {} { $client store }
    method Acc {} { $client account_id }

    method Load {} {
        set Buckets {}
        set Seen {}
        set Head {}
        set Dirty {}
        if {[catch {[$self Store] module_prefix [$self Acc] $MODULE} rows]} return
        foreach {key value} $rows {
            set text [encoding convertfrom utf-8 $value]
            if {[catch {dict size $text}]} continue
            switch -glob -- $key {
                b:* {
                    set bid [string range $key 2 end]
                    if {![IsBid $bid]} continue
                    dict set Buckets $bid [dict create entries [dict getdef $text entries {}] \
                        gc [dict getdef $text gc 0]]
                    if {[dict getdef $text seen ""] ne ""} { dict set Seen $bid [dict get $text seen] }
                    if {[dict getdef $text dirty 0]} { dict set Dirty $bid 1 }
                }
                state {
                    set Head [dict getdef $text head {}]
                    set HeadDirty [dict getdef $text head_dirty 0]
                    set Hlc [dict getdef $text hlc 0]
                }
            }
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
            $MODULE state [dict create head $Head head_dirty $HeadDirty hlc $Hlc]]]}
    }

    # -- the clock -----------------------------------------------------------

    method Tick {} {
        set now [tacky::clock microseconds]
        set Hlc [expr {$now > $Hlc ? $now : $Hlc + 1}]
        return $Hlc
    }

    method Saw {ts} {
        if {[string is entier -strict $ts] && $ts > $Hlc} { set Hlc $ts }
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
    # that is later).
    method Compact {bid} {
        set b [dict get $Buckets $bid]
        set entries [dict get $b entries]
        set newest 0
        dict for {k e} $entries { if {[dict get $e ts] > $newest} { set newest [dict get $e ts] } }
        set horizon [expr {$newest - $GC_US}]
        set gc [dict getdef $b gc 0]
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
            }
        }
        dict set Buckets $bid [dict create entries $entries gc $gc]
    }

    method BucketXml {bid} {
        set b [dict get $Buckets $bid]
        set entries [dict get $b entries]
        set gc [dict get $b gc]
        set attrs [list -id $bid]
        if {$gc > 0} { lappend attrs -gc $gc }
        ::tacky::core::xml::write [j bucket -ns $NODE {*}$attrs {
            foreach k [lsort [dict keys $entries]] {
                set e [dict get $entries $k]
                lassign [split $k \x00] ns key
                set a [list -space $ns -k $key -ts [dict get $e ts] -dev [dict get $e dev]]
                if {[dict getdef $e pre 0]} { lappend a -pre 1 }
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

    # {bid {entries .. gc G}} of a bucket's plaintext; an error for one
    # that is no bucket of ours (or of another layout).
    proc ParseBucket {xml itemId} {
        if {[catch {::tacky::core::xml::parse $xml} n] || [dict get $n tag] ne "bucket"
                || [dict get $n ns] ne $NODE} {
            error "not a bucket"
        }
        if {[xsearch $n -get @id] ne $itemId} { error "a bucket under another id" }
        set gc [xsearch $n -get @gc]
        if {![string is entier -strict $gc] || $gc < 0} { set gc 0 }
        set entries {}
        xsearch $n e -script en {
            set ns [xsearch $en -get @space]
            set key [xsearch $en -get @k]
            set ts [xsearch $en -get @ts]
            set dev [xsearch $en -get @dev]
            if {![ValidNs $ns 0] || ![ValidKey $key]} continue
            if {![string is entier -strict $ts] || $ts <= 0} continue
            if {![string is entier -strict $dev] || $dev < 0} { set dev 0 }
            if {[BidOf $ns $key] ne $itemId} continue
            set del [expr {[xsearch $en -get @del] in {1 true}}]
            set pre [expr {[xsearch $en -get @pre] in {1 true}}]
            set value [expr {$del ? "" : [xsearch $en -get body]}]
            if {!$del && ![ValidValue $value]} continue
            set k [EKey $ns $key]
            set e [dict create value $value ts $ts dev $dev del $del u 0 pre $pre]
            if {[Newer $e [dict getdef $entries $k ""]]} { dict set entries $k $e }
        }
        dict create entries $entries gc $gc
    }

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
            if {![string is entier -strict $dev]} { set dev 0 }
            if {![string is entier -strict $size]} { set size 0 }
            dict set out $bid [dict create ts $ts dev $dev sha [xsearch $bn -get @sha] size $size]
        }
        return $out
    }

    # -- the session -----------------------------------------------------------

    method OnReady {args} {
        incr ReadSerial
        set NoPepTold 0
        set Fetching {}
        set UnreadBids {}
        set HeadUnread 0
        set UnreadSince {}
        tacky::clock after cancel $GraceToken
        set GraceToken ""
        set RereadWanted 0
        set InFlight {}
        if {![catch {$client anonymous} anon] && $anon} { set State local; return }
        if {[$self Dev] == 0} {
            set State local
            $self Settle
            return
        }
        set State reading
        set serial $ReadSerial
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $NODE { j item -id head }
        }] -command [mymethod OnHeadRead $serial]
    }

    method OnResumed {args} {
        if {$State eq "offline"} {
            set State [expr {[$self Dev] == 0 ? "local" : "ready"}]
        }
        $self Settle
    }

    method OnDown {args} {
        if {$State ne "local"} { set State offline }
        set Fetching {}
        set InFlight {}
        incr ReadSerial
        tacky::clock after cancel $PublishToken
        tacky::clock after cancel $MergeToken
        tacky::clock after cancel $HeadToken
        set PublishToken ""
        set MergeToken ""
        set HeadToken ""
        tacky::clock after cancel $GraceToken
        set GraceToken ""
    }

    # An identity made after the read: the store can be sealed now.
    method OnIdentity {args} {
        if {$State eq "local" && [$client conn state] eq "connected"} { $self OnReady }
    }

    # Our own devices changed: an item not sealed to this device may be now.
    method OnTrustList {args} {
        if {![dict exists $args -jid] || [jid norm [dict get $args -jid]] ne [$client bare]} return
        if {![dict size $UnreadBids] && !$HeadUnread} return
        if {$State eq "reading"} { set RereadWanted 1; return }
        if {$State eq "ready" && !$RereadWanted} {
            set RereadWanted 1
            tacky::clock after idle [mymethod Reread]
        }
    }

    method Reread {} {
        set RereadWanted 0
        if {$State eq "ready" && ([dict size $UnreadBids] || $HeadUnread)} { $self OnReady }
    }

    method ready {} { expr {$State eq "ready" || $State eq "local"} }

    method whenReady {cmd} {
        if {[$self ready] && $State ne "local"} { {*}$cmd; return }
        lappend Waiting $cmd
    }

    # {*}CMD at every settle of a session's store, `ready` or `local`
    # (syncmigrate.tcl), before <Synced>.
    method onSettle {cmd} { lappend SettleHooks $cmd }

    method Settle {} {
        if {![$self ready]} return
        foreach cmd $SettleHooks { catch {{*}$cmd} }
        # `migrated` reached here is kept from now on (Migrated).
        catch {$self Migrated}
        if {$State eq "ready"} {
            $client emit sync <Synced>
            $self Flush
        }
        set w $Waiting
        set Waiting {}
        if {$State eq "ready"} { foreach cmd $w { catch {{*}$cmd} } } else { set Waiting $w }
    }

    # The text of a sealed item of the node, or an error: errorcode
    # {TACKY_PTE_SEAL UNREADABLE} counts it for a re-read.
    method Open {itemNode} {
        set id [xsearch $itemNode -get @id]
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc eq ""} { error "not sealed" }
        lassign [$client pte_seal openPte $NODE $id $enc] ts text
        $self Saw $ts
        return $text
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
            }
        } else {
            set sawHead 0
            xsearch $stanza pubsub items item -script itemNode {
                if {[xsearch $itemNode -get @id] ne "head"} continue
                set sawHead 1
                if {[catch {ParseHead [$self Open $itemNode]} remote opts]} {
                    $self Unopened $opts $remote "the store's head"
                    set remote {}
                }
            }
        }
        # A node there with no head (its writer stopped between a bucket and
        # the head): no head to go by either.
        set headless [expr {[xsearch $stanza -get @type] ne "error" && !$sawHead}]
        if {$HeadUnread || $headless} {
            # No head to go by: every bucket of the node, at once.
            set Fetching [list *]
            $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
                j items -node $NODE
            }] -command [mymethod OnBucketsRead $serial [list *]]
            return
        }
        $self MergeHead $remote
        # What the node holds that this device has not read.
        set want {}
        dict for {bid l} $remote {
            if {[dict getdef $Seen $bid ""] ne [dict get $l sha]} { lappend want $bid }
        }
        set Fetching $want
        if {![llength $want]} {
            $self ReadDone
            return
        }
        for {set i 0} {$i < [llength $want]} {incr i $FETCH_BATCH} {
            set ids [lrange $want $i [expr {$i + $FETCH_BATCH - 1}]]
            $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
                j items -node $NODE { foreach id $ids { j item -id $id } }
            }] -command [mymethod OnBucketsRead $serial $ids]
        }
    }

    method Unopened {opts why what {bid head}} {
        if {[lindex [dict getdef $opts -errorcode {}] 1] in {UNREADABLE UNVERIFIED}} {
            if {$bid eq "head"} { set HeadUnread 1 } else { dict set UnreadBids $bid 1 }
            if {![dict exists $UnreadSince $bid]} { dict set UnreadSince $bid [tacky::clock milliseconds] }
            jlog debug "sync: $what is not readable here yet: $why"
        } else {
            jlog inform "sync: $what was refused: $why"
        }
    }

    method OnBucketsRead {serial ids stanza} {
        if {$serial != $ReadSerial} return
        if {[xsearch $stanza -get @type] ne "error"} {
            xsearch $stanza pubsub items item -script itemNode {
                if {[xsearch $itemNode -get @id] ne "head"} { $self TakeBucket $itemNode }
            }
        }
        foreach id $ids {
            set Fetching [lsearch -all -inline -not -exact $Fetching $id]
        }
        if {![llength $Fetching]} { $self ReadDone }
    }

    method ReadDone {} {
        if {$State ne "reading"} return
        set State ready
        $self Settle
        if {$RereadWanted} {
            set RereadWanted 0
            if {[dict size $UnreadBids] || $HeadUnread} {
                set RereadWanted 1
                tacky::clock after idle [mymethod Reread]
            }
        }
    }

    # A bucket item from the node (a read or an event) merged in.
    method TakeBucket {itemNode} {
        set bid [xsearch $itemNode -get @id]
        if {![IsBid $bid]} return
        if {[catch {$self Open $itemNode} xml opts]} {
            $self Unopened $opts $xml "bucket $bid" $bid
            if {[dict exists $UnreadBids $bid]} {
                set signer ""
                catch {
                    set enc [::xmpp::client::pte::find $itemNode]
                    set signer [xsearch [dict get [::xmpp::client::pte::unwrap $enc] inner] sig -get @by]
                }
                dict set UnreadBids $bid $signer
            }
            return
        }
        dict unset UnreadBids $bid
        dict unset UnreadSince $bid
        if {[catch {ParseBucket $xml $bid} remote]} {
            jlog inform "sync: bucket $bid was not read: $remote"
            return
        }
        dict set Seen $bid [Sha $xml]
        $self Merge $bid $remote
    }

    # The node's head lines merged with ours (the newer per bucket); 1
    # when ours is ahead of the node's somewhere.
    method MergeHead {remote} {
        set ahead 0
        dict for {bid l} $remote {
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

    # $remote's entries into bucket $bid here; a bucket this device holds
    # more of goes up again (after the jitter).
    method Merge {bid remote} {
        set here [dict getdef $Buckets $bid [dict create entries {} gc 0]]
        set entries [dict get $here entries]
        set rentries [dict get $remote entries]
        set rgc [dict get $remote gc]
        set changed {}
        set merged 0
        set ahead 0
        dict for {k e} $rentries {
            $self Saw [dict get $e ts]
        }
        dict for {k e} $rentries {
            set mine [dict getdef $entries $k ""]
            lassign [split $k \x00] ns key
            set r [$self Resolve $ns $key $e $mine]
            if {$r eq ""} {
                if {$mine ne "" && [Newer $mine $e]} { set ahead 1 }
                continue
            }
            lassign $r e m
            dict set entries $k $e
            if {$m} {
                # A merge made here: new to every device, this one's host too.
                lappend changed $k
                set merged 1
                set ahead 1
            } elseif {$mine eq "" ? ![dict get $e del] : 1} {
                lappend changed $k
            }
        }
        dict for {k e} $entries {
            if {[dict exists $rentries $k]} continue
            # Gone from the node below its horizon: deleted and forgotten
            # there, unless it was written here and never went up.
            if {[dict get $e ts] < $rgc && ![dict getdef $e u 0]} {
                dict unset entries $k
                continue
            }
            set ahead 1
        }
        set gc [expr {max([dict get $here gc], $rgc)}]
        if {[dict size $entries]} {
            dict set Buckets $bid [dict create entries $entries gc $gc]
        } else {
            dict unset Buckets $bid
        }
        if {$ahead} {
            dict set Dirty $bid 1
            $self ScheduleMerge
        } elseif {![dict exists $InFlight $bid]} {
            dict unset Dirty $bid
        }
        $self SaveBucket $bid
        if {$merged} { $self SaveState }
        foreach k $changed {
            set e [dict get $entries $k]
            lassign [split $k \x00] ns key
            $self Tell $ns $key $e 1
        }
    }

    # -- merging (section 4.1) -------------------------------------------------

    # What (ns, key) holds once entry $e meets $mine ("" for none): "" when
    # $mine stays as it is, else {entry merged}: $e itself (merged 0), or a
    # merge of the two under a fresh stamp from this device (merged 1).
    # Last writer wins, but a well-known key (syncmerge.tcl's rule) merges
    # where the newer was written without the older in view:
    #   - the newer is `pre` (written before its device saw the account's
    #     move done) and the older a live entry that is not: a value is
    #     merged in, a tombstone gives the older value back (its writer
    #     deleted only what it wrote itself);
    #   - $e is the move's own live entry ($move 1, an old item's value
    #     under its old stamp, which nobody writing the store saw): merged
    #     with a live $mine when $e is the newer, or $mine is `pre`, or the
    #     key is `workspaces` (every part of it stamped, so the merge is
    #     exact whoever saw what).
    # A merge that cannot be made (a value not the JSON its key holds, or
    # one over 16 KiB merged) is last writer wins, and for the move an error
    # (TACKY SYNC MERGE): what it moves is then not taken, its node kept.
    method Resolve {ns key e mine {move 0}} {
        if {[Newer $e $mine]} {
            set win $e
            set lose $mine
            set incoming 1
        } elseif {[Newer $mine $e]} {
            set win $mine
            set lose $e
            set incoming 0
        } else {
            return ""
        }
        set keep [expr {$incoming ? [list $e 0] : ""}]
        set rule [::tacky_syncmerge::rule $ns $key]
        if {$rule eq "" || $lose eq "" || [dict get $lose del]} { return $keep }
        set winPre [dict getdef $win pre 0]
        set losePre [dict getdef $lose pre 0]
        set moveLive [expr {$move && ![dict get $e del]}]
        if {$winPre && !$losePre} {
            set why pre
        } elseif {$moveLive && $incoming} {
            set why move
        } elseif {$moveLive && ![dict get $win del] && ($winPre || $rule eq "workspaces")} {
            set why move
        } else {
            return $keep
        }
        if {[dict get $win del]} {
            set value [dict get $lose value]
        } elseif {[catch {::tacky_syncmerge::merge $rule [dict get $win value] [dict get $lose value]} value]
                || ![ValidValue $value]} {
            jlog inform "sync: $ns/[string length $key]-byte key could not be merged ($why): [string range $value 0 199]"
            if {$move} {
                return -code error -errorcode {TACKY SYNC MERGE} \
                    "sync: the moved value could not be merged into the store's newer one"
            }
            return $keep
        }
        # Nothing the newer lacks: it stands as it is.
        if {![dict get $win del] && $value eq [dict get $win value]} { return $keep }
        list [dict create value $value ts [$self Tick] dev [$self Dev] del 0 u 1 pre 0] 1
    }

    # 1 while an entry written here is `pre` (section 4.1): this device has
    # not moved its own copies, or has not seen the account's move done
    # (the marker `tacky`/`migrated` not in its store). Never in a client
    # without the move, or an anonymous one.
    method Early {} {
        if {![catch {$client anonymous} anon] && $anon} { return 0 }
        if {[catch {$client syncmigrate localDone} dev]} { return 0 }
        set m [$self raw tacky migrated]
        expr {!$dev || $m eq "" || [dict get $m del]}
    }

    method Tell {ns key e remote} {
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
                    $self Unopened $opts $remote "the store's head"
                    continue
                }
                set headSeen 1
                set HeadUnread 0
                dict unset UnreadSince head
                if {[$self MergeHead $remote]} { $self ScheduleHead }
                # A bucket the head names that no event brought.
                set want {}
                dict for {bid l} $remote {
                    if {[dict getdef $Seen $bid ""] ne [dict get $l sha]
                            && [dict get $l dev] != [$self Dev]} { lappend want $bid }
                }
                if {[llength $want] && $State eq "ready"} {
                    $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
                        j items -node $NODE { foreach id [lrange $want 0 7] { j item -id $id } }
                    }] -command [mymethod OnBucketsLate $ReadSerial]
                }
            } else {
                $self TakeBucket $itemNode
            }
        }
    }

    method OnBucketsLate {serial stanza} {
        if {$serial != $ReadSerial || [xsearch $stanza -get @type] eq "error"} return
        xsearch $stanza pubsub items item -script itemNode { $self TakeBucket $itemNode }
    }

    # -- writing -----------------------------------------------------------

    # Entry $e for (ns, key) here when it beats what is held, or what it
    # merges into (Resolve; $move: the move's own entry): "" when nothing
    # changed, else {entry merged} as now held.
    method Write {ns key e {move 0}} {
        set bid [BidOf $ns $key]
        set k [EKey $ns $key]
        set b [dict getdef $Buckets $bid [dict create entries {} gc 0]]
        set mine [dict getdef [dict get $b entries] $k ""]
        set r [$self Resolve $ns $key $e $mine $move]
        if {$r eq ""} { return "" }
        lassign $r e merged
        # The limits, before anything changes.
        lassign [$self Totals] n bytes
        set add [EntrySize $k $e]
        if {$mine eq ""} { incr n } else { incr bytes -[EntrySize $k $mine] }
        if {$n > $MAX_ENTRIES || $bytes + $add > $MAX_BYTES} {
            return -code error -errorcode {TACKY SYNC FULL} \
                "sync: the store would hold more than $MAX_ENTRIES entries or $MAX_BYTES bytes"
        }
        set old [dict getdef $Buckets $bid ""]
        dict set b entries $k $e
        dict set Buckets $bid $b
        if {[string length [encoding convertto utf-8 [$self BucketXml $bid]]] > $MAX_BUCKET} {
            if {$old eq ""} { dict unset Buckets $bid } else { dict set Buckets $bid $old }
            return -code error -errorcode {TACKY SYNC FULL} \
                "sync: the key's bucket would pass $MAX_BUCKET bytes"
        }
        dict set Dirty $bid 1
        $self SaveBucket $bid
        $self SaveState
        $self SchedulePublish
        list $e $merged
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
            return [View $ns $key $cur]
        }
        # Written before this device saw the account's move: merged into
        # what it never saw, rather than over it (section 4.1).
        set pre [expr {[::tacky_syncmerge::rule $ns $key] ne "" && [$self Early]}]
        set e [dict create value $value ts [$self Tick] dev [$self Dev] del 0 u 1 pre $pre]
        lassign [$self Write $ns $key $e] e merged
        $self Tell $ns $key $e $merged
        View $ns $key $e
    }

    tackymethod get {args} {
        lassign [$self Args get {*}$args] ns key
        View $ns $key [$self raw $ns $key]
    }

    tackymethod delete {args} {
        lassign [$self Args delete {*}$args] ns key
        set cur [$self raw $ns $key]
        if {$cur eq "" || [dict get $cur del]} { return [View $ns $key $cur] }
        # Early, the delete of a value written early too: it took away only
        # what its writer wrote (section 4.1). Of any other, it saw what it
        # deleted.
        set pre [expr {[dict getdef $cur pre 0] && [::tacky_syncmerge::rule $ns $key] ne "" && [$self Early]}]
        set e [dict create value "" ts [$self Tick] dev [$self Dev] del 1 u 1 pre $pre]
        lassign [$self Write $ns $key $e] e merged
        $self Tell $ns $key $e $merged
        View $ns $key $e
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
        set last [expr {[llength $out] ? [dict get [lindex $out end] key] : ""}]
        dict create entries $out more $more last $last
    }

    tackymethod status {args} {
        lassign [$self Totals] n bytes
        dict create state $State entries $n bytes $bytes max_entries $MAX_ENTRIES \
            max_bytes $MAX_BYTES pending [dict size $Dirty] migrated [$self Migrated]
    }

    # This device's move is complete (syncmigrate.tcl): its own copies
    # moved, and the account's old nodes moved (`tacky`/`migrated`, nodes
    # still to delete or not) or this store never reaching the server
    # (`local`: no OMEMO identity, no private PEP). Once true on this
    # device it stays true (kept, syncmigrate reached): a store `local` for
    # a while that then reaches the server before the account's move is
    # done does not take it back; what its host writes meanwhile is `pre`
    # (Early) and merged into what the move brings. An anonymous session
    # has nothing to move.
    method Migrated {} {
        if {![catch {$client anonymous} anon] && $anon} { return 1 }
        if {![catch {$client syncmigrate reached} r] && $r} { return 1 }
        set dev 1
        catch {set dev [$client syncmigrate localDone]}
        set m [$self raw tacky migrated]
        set account [expr {$m ne "" && ![dict get $m del]}]
        if {!($dev && ($account || $State eq "local"))} { return 0 }
        catch {$client syncmigrate setReached}
        return 1
    }

    # -- internal ------------------------------------------------------------

    method raw {ns key} {
        set bid [BidOf $ns $key]
        if {![dict exists $Buckets $bid]} { return "" }
        dict getdef [dict get $Buckets $bid entries] [EKey $ns $key] ""
    }

    # Every entry of namespace $ns held here: {key {value V ts T dev D del
    # 0|1 ...} ...}.
    method entries {ns} {
        set out {}
        dict for {bid b} $Buckets {
            dict for {k e} [dict get $b entries] {
                lassign [split $k \x00] kns key
                if {$kns eq $ns} { lappend out $key $e }
            }
        }
        return $out
    }

    method put {ns key value ts {dev 0} {del 0} {move 0}} {
        if {![ValidNs $ns 0] || ![ValidKey $key] || ![ValidValue $value]} {
            error "sync put: not an entry the store takes: $ns $key"
        }
        $self Saw $ts
        set e [dict create value $value ts $ts dev $dev del $del u 1 pre 0]
        set r [$self Write $ns $key $e $move]
        if {$r eq ""} { return 0 }
        lassign $r e merged
        $self Tell $ns $key $e $merged
        return 1
    }

    # -- publishing ----------------------------------------------------------

    method SchedulePublish {} {
        if {$PublishToken eq "" && $State eq "ready"} {
            set PublishToken [tacky::clock after $::tacky_sync::PUBLISH_MS [mymethod Flush]]
        }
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
            set left [expr {$since + $::tacky_sync::UNREAD_GRACE_MS - $now}]
            if {$left <= 0} {
                if {$bid eq "head"} { set HeadUnread 0 } else { dict unset UnreadBids $bid }
                dict unset UnreadSince $bid
                jlog inform "sync: $bid is still not readable here; this device's entries go up over it"
            } elseif {$next eq "" || $left < $next} {
                set next $left
            }
        }
        if {$next ne "" && $GraceToken eq "" && [dict size $Dirty]} {
            set GraceToken [tacky::clock after $next [mymethod OnGrace]]
        }
        if {![dict size $UnreadBids] || [catch {$client omemo handle} h] || $h eq ""} return
        dict for {bid signer} $UnreadBids {
            if {$signer eq "" || ![string is entier -strict $signer] || [$h mayBeOwn $signer]} continue
            jlog inform "sync: bucket $bid was sealed by a device of ours no longer listed ($signer) and is not readable here; this device's entries go up over it"
            dict unset UnreadBids $bid
        }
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
        $self Compact $bid
        set xml [$self BucketXml $bid]
        set ts [$self Tick]
        set sealed [$client pte_seal sealFor "the sync store" $NODE $bid $ts $xml usable]
        if {$sealed eq ""} {
            set State local
            return
        }
        set sha [Sha $xml]
        dict set InFlight $bid [dict create ts $ts sha $sha size [string length [encoding convertto utf-8 $xml]] xml $xml]
        $client pubsub publishPrivate $NODE [j item -id $bid { j #as-is $sealed }] \
            [::xmpp::client::pte_seal::privateOptions max] [mymethod OnPublished $bid $ReadSerial]
    }

    method OnPublished {bid serial stanza} {
        if {$serial != $ReadSerial} return
        set f [dict getdef $InFlight $bid ""]
        dict unset InFlight $bid
        if {[xsearch $stanza -get @type] eq "error"} {
            set cond [::xmpp::client::pte_seal::errorCondition $stanza]
            if {$cond in {feature-not-implemented service-unavailable}} {
                if {!$NoPepTold} { $client emit sync <Failed> -reason no_pep }
                set NoPepTold 1
            } else {
                $client emit sync <Failed> -reason $cond
            }
            return
        }
        if {$f eq ""} return
        # Entries that changed while it was on its way stay dirty.
        set now [$self BucketXmlIfAny $bid]
        if {$now eq [dict get $f xml]} { dict unset Dirty $bid }
        # What went up is no longer unsent.
        if {[dict exists $Buckets $bid]} {
            set b [dict get $Buckets $bid]
            set entries [dict get $b entries]
            dict for {k e} $entries {
                if {[dict get $e ts] <= [dict get $f ts]} { dict set entries $k u 0 }
            }
            dict set b entries $entries
            dict set Buckets $bid $b
            if {![dict size $entries]} { dict unset Buckets $bid }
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

    method BucketXmlIfAny {bid} {
        if {![dict exists $Buckets $bid]} { return "" }
        set saved [dict get $Buckets $bid]
        $self Compact $bid
        set xml [$self BucketXml $bid]
        dict set Buckets $bid $saved
        return $xml
    }

    method PublishHead {} {
        tacky::clock after cancel $HeadToken
        set HeadToken ""
        if {$State ne "ready" || !$HeadDirty || $HeadUnread} return
        set xml [$self HeadXml]
        set sealed [$client pte_seal sealFor "the sync store" $NODE head [$self Tick] $xml usable]
        if {$sealed eq ""} return
        set HeadDirty 0
        $self SaveState
        $client pubsub publishPrivate $NODE [j item -id head { j #as-is $sealed }] \
            [::xmpp::client::pte_seal::privateOptions max] [mymethod OnHeadPublished $ReadSerial]
    }

    method OnHeadPublished {serial stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        set HeadDirty 1
        $self SaveState
        jlog inform "sync: the store's head could not be published: [::xmpp::client::pte_seal::errorCondition $stanza]"
    }

    # 1 when nothing is waiting to go up.
    method quiet {} {
        expr {![dict size $Dirty] && ![dict size $InFlight] && !$HeadDirty}
    }

    # -- reading back (syncmigrate.tcl) ----------------------------------------

    # $entries {ns key ts ...}: every one on the node at ts or newer?
    method verify {entries cmd} {
        set bids [lsort -unique [lmap {ns key ts} $entries { BidOf $ns $key }]]
        if {![llength $bids]} { {*}$cmd 1; return }
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $NODE { foreach id $bids { j item -id $id } }
        }] -command [mymethod OnVerify $entries $bids $cmd]
    }

    method OnVerify {entries bids cmd stanza} {
        if {[xsearch $stanza -get @type] eq "error"} { {*}$cmd 0; return }
        set got {}
        set xmls {}
        xsearch $stanza pubsub items item -script itemNode {
            set bid [xsearch $itemNode -get @id]
            if {[catch {ParseBucket [set xml [$self Open $itemNode]] $bid} b]} {
                jlog inform "sync: bucket $bid did not open on reading back: $b"
                continue
            }
            dict set got $bid $b
            dict set xmls $bid $xml
        }
        set early {}
        foreach {ns key ts} $entries {
            set bid [BidOf $ns $key]
            set e [dict getdef [dict getdef $got $bid {entries {}}] entries [EKey $ns $key] ""]
            if {$e eq "" || [dict get $e ts] < $ts} {
                jlog inform "sync: bucket $bid did not read back with $ns/[string length $key]-byte key at its stamp"
                {*}$cmd 0
                return
            }
            # Newer, but written before its device saw the move: it may
            # lack what was moved (section 4.1).
            if {[dict get $e ts] > $ts && [dict getdef $e pre 0] && [::tacky_syncmerge::rule $ns $key] ne ""} {
                dict lappend early $bid [list $ns $key $e]
            }
        }
        # Merged here as a read of the node would: what this device holds of
        # the moved value goes up over it before the move counts it there.
        set again 0
        dict for {bid list} $early {
            dict set Seen $bid [Sha [dict get $xmls $bid]]
            $self Merge $bid [dict get $got $bid]
            foreach l $list {
                lassign $l ns key e
                if {[Newer [$self raw $ns $key] $e]} { set again 1 }
            }
        }
        {*}$cmd [expr {$again ? "again" : 1}]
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
}
