# tacky_syncmigrate - the one-time move of the account's older feature
# nodes into the sync store and shared items (docs/protocol/sync-0.md
# section 7), and their deletion once the new data is on the server.
#
# Per device, once: its own copies (step 0). Per account, once a session's
# store read settled (`ready`, sync onSettle), unless the store holds
# `tacky`/`migrated`, the whole move (which takes this device's copies too):
#
#   0. This device's copies (the settings of the older modules: drafts,
#      pins, chat styles, the publish flag, the installation's tags list)
#      into the store under their own stamps by step 2's rules, at once,
#      in any settled state (`local` too: no OMEMO identity, no private
#      PEP); once per device (module state syncmigrate/local), whether or
#      not another device did the account's move. Nothing is read from or
#      deleted on the server.
#   1. Read each old node, under its 1.3 name and its 1.2 urn:tacky: name
#      (a 1.2 item opens under urn:tacky:sealed:1, pte_seal openLegacy), and
#      take this device's own copies the older modules kept in its settings
#      (drafts, pins, chat styles, the publish flag, the installation's
#      tags list, our profile style and cover with their bytes).
#   2. Write the well-known `shared` entries under the old stamps (section
#      7.2); a whole list (pins, chat styles, the publish flag) only when
#      newer than one a move took before (`tacky`/`migrate-lists`), a chat
#      an older list put and it lacks given a tombstone. Publish the shared
#      items (profile-style, cover) we have none of yet, never one without
#      its image.
#   3. Once the store is quiet, read it back (sync verify) and our shared
#      items (shared refresh): every entry there at its stamp or newer, each
#      item present.
#   4. Only then delete each old node all of whose items were taken (or
#      that holds none). A node with an item another device of ours may
#      open, an entry the store refused, a shared item not there, a read or
#      a delete that failed, is left to be tried again; one with an item
#      nobody can open or parse (signed by a device no longer ours, not
#      sealed) is kept as it is. The 1.2 names of the lists libtacky keeps
#      on their 1.3 nodes (mute, chatpins, ...) are deleted once that 1.3
#      node holds an item.
#   5. `tacky`/`migrated` {"v":1} whatever was left, the nodes to try again
#      in `tacky`/`migrate-left`, and <Migrated>.
#
# Later sessions read only the nodes `migrate-left` names (once a session,
# each node with a backoff, RETRY_*: the next session, then an hour, two,
# ... at most a week apart; after RETRY_TRIES tries this device gives the
# node up, kept in module state syncmigrate/gaveup and never deleted): what
# opens now is moved and the node deleted as above; nothing of this
# device's and no shared item is written again.
#
# The entries are put with the store's merge for the move (sync put MOVE,
# docs/protocol/sync-0.md section 4.1): a moved value meeting a newer entry
# written before the move was seen is merged into it, not lost to it.
#
# Two devices doing it at once write the same stamped entries; a delete
# answered item-not-found counts as done. To be removed in 1.4 with the
# legacy parsers it keeps (tags.tcl's list, the chat style reader below).

tacky::type tacky_syncmigrate {
    option -client -readonly yes

    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    # name -> {new-node urn-node}: the nodes whose content moves.
    typevariable MOVED {
        drafts      {https://ns.another.im/drafts/0 urn:tacky:drafts:0}
        pins        {https://ns.another.im/pins/0 urn:tacky:pins:0}
        tags        {https://ns.another.im/tags/0 urn:tacky:tags:0}
        chatstyle   {https://ns.another.im/chatstyle/0 urn:tacky:chatstyle:0}
        publish     {https://ns.another.im/style-publish/0 {}}
    }
    # The public nodes of our own profile that move to shared items, by the
    # shared item's key.
    typevariable PROFILE_NODES {
        profile-style {https://ns.another.im/profile-style/0 https://ns.another.im/profile-style/0#wallpaper}
        cover         {https://ns.another.im/cover/0#metadata https://ns.another.im/cover/0#data}
    }
    # urn node -> its 1.3 node: the lists libtacky keeps, whose 1.2 copy
    # goes once the 1.3 node holds an item.
    typevariable KEPT {
        urn:tacky:mute:0              https://ns.another.im/mute/0
        urn:tacky:chatpins:0          https://ns.another.im/chatpins/0
        urn:tacky:chatunread:0        https://ns.another.im/chatunread/0
        urn:tacky:omemo-chats:0       https://ns.another.im/omemo-chats/0
        urn:tacky:omemo-trust:0       https://ns.another.im/omemo-trust/0
        urn:tacky:autofetch-senders:0 https://ns.another.im/autofetch-senders/0
        urn:tacky:stories-viewed:0    https://ns.another.im/stories-viewed/0
        urn:tacky:matrix-secrets:0    https://ns.another.im/matrix-secrets/0
        urn:tacky:matrix-verified:0   https://ns.another.im/matrix-verified/0
        urn:tacky:omemo-link:0        https://ns.another.im/omemo-link/0
        urn:tacky:drafts-keys:0       https://ns.another.im/drafts-keys/0
    }
    # Nodes neither read nor kept by anything: deleted when present.
    typevariable DEAD {urn:tacky:autofetch:0 https://ns.another.im/autofetch/0}

    variable client
    # The run of this session: "" for none; else a dict.
    variable Run ""
    variable Serial 0
    # The wait for the store to go quiet before it is read back.
    variable QuietToken ""
    # 1 once this session tried the left nodes again.
    variable Retried 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client sync onSettle [mymethod OnSettled]
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self <Interrupted> [mymethod OnDown]
    }

    destructor {
        tacky::clock after cancel $QuietToken
        catch {$client bus unsubscribe $self}
    }

    method OnDown {args} {
        set Run ""
        tacky::clock after cancel $QuietToken
        set QuietToken ""
    }

    method Done {} {
        set m [$client sync raw tacky migrated]
        expr {$m ne "" && ![dict get $m del]}
    }

    # A store entry of ours (ns tacky) as JSON parsed, or "" when absent.
    method Raw {key} {
        set e [$client sync raw tacky $key]
        if {$e eq "" || [dict get $e del] || [catch {::tacky::core::json::parse [dict get $e value]} v]} {
            return ""
        }
        return $v
    }

    # The old nodes the account's move left to try again (tacky/migrate-left).
    method LeftNodes {} {
        set v [$self Raw migrate-left]
        if {[catch {llength $v}]} { return {} }
        return $v
    }

    method OnReady {args} { set Retried 0 }

    # This device's own copies moved (module state syncmigrate/local): the
    # part of the move each device does once, whatever the account's.
    method localDone {} {
        expr {[[$client store] module_get_text [$client account_id] syncmigrate local] eq "1"}
    }

    method SetLocalDone {} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] syncmigrate local 1]]}
    }

    # `sync status` said migrated on this device once (sync Migrated): it
    # stays so.
    method reached {} {
        expr {[[$client store] module_get_text [$client account_id] syncmigrate reached] eq "1"}
    }

    method setReached {} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] syncmigrate reached 1]]}
    }

    # This device's module state syncmigrate/$key as a dict ({} for none).
    method State {key} {
        set v [[$client store] module_get_text [$client account_id] syncmigrate $key]
        if {[catch {dict size $v}]} { return {} }
        return $v
    }

    method SetState {key value} {
        set acc [$client account_id]
        set op [expr {[dict size $value]
            ? [::tacky::core::storage::op_module_put_text $acc syncmigrate $key $value]
            : [::tacky::core::storage::op_module_delete $acc syncmigrate $key]}]
        catch {[$client store] commit [list $op]}
    }

    # The left nodes due to be tried again this session: none this device
    # gave up, each past its backoff (module state syncmigrate/retry, node ->
    # {tries N next MS}).
    method Due {left} {
        set st [$self State retry]
        set gave [$self State gaveup]
        set now [tacky::clock milliseconds]
        lmap node $left {
            if {[dict exists $gave $node]} continue
            if {[dict getdef [dict getdef $st $node {}] next 0] > $now} continue
            set node
        }
    }

    # After a run that tried $ran: each still to try again one try more and
    # its next try put off (the next session after the first, then
    # RETRY_FIRST_MS doubling up to RETRY_MAX_MS), given up after
    # RETRY_TRIES tries (logged, kept in syncmigrate/gaveup, the node never
    # deleted); one no longer left forgotten.
    method Backoff {ran retry} {
        set st [$self State retry]
        set gave [$self State gaveup]
        set now [tacky::clock milliseconds]
        foreach node $ran {
            if {$node ni $retry} {
                dict unset st $node
                continue
            }
            set tries [expr {[dict getdef [dict getdef $st $node {}] tries 0] + 1}]
            if {$tries >= $::tacky_syncmigrate::RETRY_TRIES} {
                jlog inform "sync migrate: $node still not moved after $tries tries; given up on this device, kept as it is"
                dict unset st $node
                dict set gave $node $now
                continue
            }
            set wait [expr {$tries < 2 ? 0
                : min($::tacky_syncmigrate::RETRY_FIRST_MS * (2 ** min($tries - 2, 30)), $::tacky_syncmigrate::RETRY_MAX_MS)}]
            dict set st $node [dict create tries $tries next [expr {$now + $wait}]]
        }
        # A node given up that is no longer left (another device moved it).
        set left [$self LeftNodes]
        dict for {node at} $gave {
            if {$node ni $left && $node ni $retry} { dict unset gave $node }
        }
        $self SetState retry $st
        $self SetState gaveup $gave
    }

    # At every settle of the store (sync onSettle), `ready` or `local`.
    method OnSettled {args} {
        if {!$::tacky_syncmigrate::ENABLED} return
        if {$Run ne ""} return
        if {![catch {$client anonymous} anon] && $anon} return
        set state [dict get [$client sync status] state]
        # A store that does not reach the server (no OMEMO identity, no
        # private PEP): this device's copies go into it all the same.
        if {$state eq "local"} {
            if {![$self localDone]} { $self LocalPart }
            return
        }
        if {$state ne "ready"} return
        # The account's move, this device's copies with it.
        if {![$self Done]} {
            $self start
            return
        }
        # Another device did the account's: this device's copies.
        if {![$self localDone]} { $self LocalPart }
        # The account's move is done: what it left is tried again once a
        # session at most, each node after its backoff, nothing else.
        set left [$self LeftNodes]
        if {[llength $left] && !$Retried} {
            set Retried 1
            set due [$self Due $left]
            if {[llength $due]} { $self start retry $due }
        }
    }

    # -- 0. this device's own copies -------------------------------------------

    # This device's drafts, pins, chat styles, publish flag and tags list
    # into the store under their own stamps (step 2's rules: a whole list
    # only when newer than the one a move took), at once and once; the
    # settings stay as they are. No server: the store publishes them when
    # it can. <Migrated> once this device's move is complete.
    method LocalPart {} {
        set Run [dict create serial [incr Serial] mode local local 1 nodes {} moved 0 deleted {} \
            left {} retry {} unmoved {} lists {}]
        $self Write
        set r $Run
        set Run ""
        $self SetLocalDone
        jlog inform "sync migrate: [dict get $r moved] of this device's own entries moved"
        if {[dict get [$client sync status] migrated]} {
            set unmoved [lsort -unique [dict get $r unmoved]]
            $client emit sync <Migrated> -moved [dict get $r moved] -deleted {} -left {} -unmoved $unmoved
        }
    }

    # -- 1. reading ----------------------------------------------------------

    # $mode `all`: the account's move, every old node and this device's
    # own copies; `retry`: only the old nodes $only, which an earlier move
    # left (no copy of this device's, no shared item published).
    method start {{mode all} {only {}}} {
        set serial [incr Serial]
        set Run [dict create serial $serial mode $mode local [expr {$mode eq "all"}] pending 0 \
            nodes {} profile {} moved 0 deleted {} left {} retry {} unmoved {} lists {} only $only rounds 0]
        # The old nodes, by name: {status present|absent|error items {...}
        # wait N dead N}
        set want {}
        dict for {name pair} $MOVED {
            foreach node $pair { if {$node ne ""} { lappend want $node } }
        }
        dict for {key pair} $PROFILE_NODES { lappend want {*}$pair }
        # A kept list's 1.3 node is read only when its 1.2 node is there
        # (OnFetched): an account that never had one asks nothing of it.
        lappend want {*}[dict keys $KEPT] {*}$DEAD
        if {$mode eq "retry"} {
            set want [lmap node $want { if {$node ni $only} continue; set node }]
        }
        dict set Run pending [llength $want]
        if {![llength $want]} {
            # Nothing it names is an old node of ours: not to be tried again.
            set Run ""
            if {$mode eq "retry"} {
                $self SetLeft [lmap n [$self LeftNodes] { if {$n in $only} continue; set n }]
            }
            return
        }
        foreach node $want { $self Fetch $serial $node }
    }

    method Fetch {serial node} {
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB { j items -node $node }] \
            -command [mymethod OnFetched $serial $node]
    }

    method Live {serial} { expr {$Run ne "" && [dict get $Run serial] == $serial} }

    method OnFetched {serial node stanza} {
        if {![$self Live $serial]} return
        set rec [dict create status absent items {}]
        if {[xsearch $stanza -get @type] eq "error"} {
            set cond [::xmpp::client::pte_seal::errorCondition $stanza]
            if {$cond ne "item-not-found"} { dict set rec status error }
        } else {
            dict set rec status present
            dict set rec items [xsearch $stanza pubsub items item]
        }
        dict set Run nodes $node $rec
        if {[dict exists $KEPT $node] && [dict get $rec status] eq "present"} {
            dict incr Run pending
            $self Fetch $serial [dict get $KEPT $node]
        }
        dict incr Run pending -1
        if {[dict get $Run pending] == 0} { $self Gathered $serial }
    }

    # {ts text} of a private item of $node, or an error; urn: nodes open
    # under the 1.2 mechanism.
    method OpenItem {node itemNode} {
        set id [xsearch $itemNode -get @id]
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc eq ""} { error "not sealed" }
        if {[string match urn:tacky:* $node]} {
            lassign [$client pte_seal openLegacy $node $id $enc] ts text
            # The 1.2 names inside the plaintext read as today's.
            set text [string map {urn:tacky:drafts:0 https://ns.another.im/drafts/0
                urn:tacky:pins:0 https://ns.another.im/pins/0 urn:tacky:tags:0 https://ns.another.im/tags/0
                urn:tacky:chatstyle:0 https://ns.another.im/chatstyle/0} $text]
            return [list $ts $text]
        }
        $client pte_seal openPte $node $id $enc
    }

    # Every item of a moved node opened: {ts text id} each. An item that
    # did not open keeps the node from deletion: one another device of ours
    # may open (not sealed to this one, or signed by one of ours whose key
    # is not in yet) is waited for (`wait`: the node is tried again), one
    # nobody can (not sealed, or signed by a device no longer ours) is
    # given up (`dead`: the node stays as it is, never tried again).
    method Opened {node} {
        set rec [dict getdef [dict get $Run nodes] $node {}]
        set out {}
        foreach it [dict getdef $rec items {}] {
            if {[catch {$self OpenItem $node $it} r opts]} {
                $self ItemFailed $node [$self Kind $it $opts]
                continue
            }
            lassign $r ts text
            lappend out [list $ts $text [xsearch $it -get @id]]
        }
        return $out
    }

    # wait or dead for an item that did not open (Opened).
    method Kind {itemNode opts} {
        if {[lindex [dict getdef $opts -errorcode {}] 1] ni {UNREADABLE UNVERIFIED}} { return dead }
        set signer ""
        catch {
            set enc [::xmpp::client::pte::find $itemNode]
            set signer [xsearch [dict get [::xmpp::client::pte::unwrap $enc] inner] sig -get @by]
        }
        if {![string is entier -strict $signer]} { return dead }
        if {[catch {$client omemo handle} h] || $h eq "" || [catch {$h mayBeOwn $signer} own]} { return wait }
        expr {$own ? "wait" : "dead"}
    }

    # -- 2. writing ----------------------------------------------------------

    method Gathered {serial} {
        $self Write
        if {[dict get $Run mode] ne "all"} {
            $self NextShared $serial
            return
        }
        # Then the shared items, one after the other: each only when we have
        # none under its key yet (our own items read afresh first).
        $client shared refresh -jid [$client bare] -command [mymethod OnOwnShared $serial]
    }

    method OnOwnShared {serial items} {
        if {![$self Live $serial]} return
        set have [lmap i $items {dict get $i key}]
        dict set Run profile [lmap it [$self ProfileItems] {
            if {[lindex $it 0] in $have} continue
            set it
        }]
        $self NextShared $serial
    }

    # The entries of the old data into the store, under their own stamps
    # (a tombstone where a newer list or clear says the chat has none).
    method Write {} {
        set entries {}
        foreach {k v} [$self Drafts] { lappend entries $k $v }
        foreach {k v} [$self Pins] { lappend entries $k $v }
        foreach {k v} [$self Styles] { lappend entries $k $v }
        foreach {k v} [$self Tags] { lappend entries $k $v }
        # {key {value ts ?del?}} -> the store.
        set check {}
        dict for {key vt} $entries {
            lassign $vt value ts del
            if {$del eq ""} { set del 0 }
            if {[catch {$client sync put shared $key $value $ts 0 $del 1} r]} {
                # Not in the store: the nodes it came from stay, its key told.
                jlog inform "sync migrate: $key not moved: $r"
                dict lappend Run unmoved $key
                foreach node [dict get $MOVED [KeyGroup $key]] {
                    if {$node ne ""} { $self ItemFailed $node wait }
                }
                continue
            }
            lappend check shared $key $ts
            if {!$del && $r} { dict incr Run moved }
        }
        dict set Run check $check
        # The newest whole lists taken, for every later move to go by.
        set lists [$self Lists]
        set raised 0
        dict for {k ts} [dict get $Run lists] {
            if {$ts > [dict getdef $lists $k 0]} {
                dict set lists $k $ts
                set raised 1
            }
        }
        if {$raised} {
            catch {$client sync put tacky migrate-lists [Json obj {*}$lists] \
                [tacky::clock microseconds] [$client sync Dev]}
        }
    }

    # The stamps of the newest whole lists (pins, styles, publish) a move
    # took (tacky/migrate-lists): a list as old or older is not taken again,
    # its chats would come back.
    method Lists {} {
        set v [$self Raw migrate-lists]
        if {[catch {dict size $v}]} { return {} }
        set out {}
        dict for {k ts} $v {
            if {[string is entier -strict $ts]} { dict set out $k $ts }
        }
        return $out
    }

    # 1 when a whole list $k (pins, styles, publish) at $ts is newer than
    # the one a move already took.
    method Newer {k ts} {
        expr {$ts > 0 && $ts > [dict getdef [$self Lists] $k 0]}
    }

    # Tombstones at $ts for the store's live `shared` entries matching
    # $match (a glob) older than $ts that the new whole list $keep lacks: a
    # chat the newer list no longer has, put by an older one.
    method Gone {match ts keep} {
        set out {}
        foreach {key e} [$client sync entries shared] {
            if {![string match $match $key] || [dict exists $keep $key]} continue
            if {[dict get $e del] || [dict get $e ts] >= $ts} continue
            dict set out $key [list "" $ts 1]
        }
        return $out
    }

    # The old node group (MOVED) a well-known key's value comes from.
    proc KeyGroup {key} {
        switch -glob -- $key {
            draft/*       { return drafts }
            pins/*        { return pins }
            style-publish { return publish }
            chatstyle*    { return chatstyle }
            default       { return tags }
        }
    }

    # An item of $node not taken: it did not open (Opened, Kind), did not
    # parse (dead), or what it gave did not go into the store (wait: tried
    # again). The node is not deleted.
    method ItemFailed {node kind} {
        set rec [dict getdef [dict get $Run nodes] $node {}]
        dict set Run nodes $node [dict replace $rec $kind [expr {[dict getdef $rec $kind 0] + 1}]]
    }

    # Drafts: the newest of this device's own (when the run takes them)
    # and each node's per chat; a clear here newer than all of them, or an
    # empty newest, is a tombstone, so an older copy put elsewhere goes.
    method Drafts {} {
        set best {}
        if {[dict get $Run local]} {
            foreach key [$client setting list] {
                if {[string match "draft:*" $key]} {
                    set val [$client setting get -key $key]
                    if {[llength $val] == 2 && [string is entier -strict [lindex $val 0]]} {
                        Better best [string range $key 6 end] [lindex $val 0] [lindex $val 1]
                    }
                }
            }
        }
        foreach node [dict get $MOVED drafts] {
            foreach r [$self Opened $node] {
                lassign $r ts text chat
                if {[catch {::tacky::core::xml::parse $text} n] || [dict get $n tag] ne "draft"} {
                    $self ItemFailed $node dead
                    continue
                }
                Better best $chat $ts [xsearch $n body -get body]
            }
        }
        set out {}
        dict for {chat d} $best {
            lassign $d ts text
            if {![$self Movable $chat]} continue
            set cleared [$client setting get -key draft_cleared:$chat]
            if {[string is entier -strict $cleared] && $cleared >= $ts} {
                dict set out draft/$chat [list "" $cleared 1]
            } elseif {$text eq ""} {
                dict set out draft/$chat [list "" $ts 1]
            } else {
                dict set out draft/$chat [list [Json obj text [Json str $text]] $ts]
            }
        }
        return $out
    }

    # A chat whose draft, pins and style may go to the store: a chat JID
    # that is no secret chat. A secret chat's (OTR's full JID, an MTProto
    # secret chat's) were this device's alone and stay in its settings:
    # privateChat names the chats a module claims, and the shapes of an
    # MTProto secret chat's JID are refused whether claimed or not (version
    # 0's <peer>@D/e2e-<n> and .../mtproto-<n> a settings key may still
    # carry, version 1's <peer>+e2e-<id>@D).
    method Movable {chat} {
        if {![::tacky_chatsync::IsChatJid $chat]} { return 0 }
        if {![catch {$client privateChat $chat} p] && $p ne ""} { return 0 }
        expr {![string match */e2e-* $chat] && ![string match */mtproto-* $chat]
              && ![string match *+e2e-*@* $chat]}
    }

    proc Better {varName key ts value} {
        upvar 1 $varName best
        if {![dict exists $best $key] || [lindex [dict get $best $key] 0] < $ts} {
            dict set best $key [list $ts $value]
        }
    }

    # Pinned messages: the newest whole list (this device's or a node's),
    # one entry per chat under its stamp, when newer than the list a move
    # took before; a chat an older list put and this one lacks, a
    # tombstone.
    method Pins {} {
        set ts 0
        set pins {}
        if {[dict get $Run local]} {
            set ts [$client setting get -key chatsync_pins_ts]
            if {![string is entier -strict $ts]} { set ts 0 }
            set pins [$client setting get -key chatsync_pins]
            if {[catch {dict size $pins}]} { set pins {} }
            if {$ts <= 0 && [dict size $pins]} { set ts 1 }
        }
        foreach node [dict get $MOVED pins] {
            foreach r [$self Opened $node] {
                lassign $r rts text
                if {[catch {ParsePins $text} rp]} {
                    $self ItemFailed $node dead
                    continue
                }
                if {$rts <= $ts} continue
                set ts $rts
                set pins $rp
            }
        }
        if {![$self Newer pins $ts]} { return {} }
        set out {}
        dict for {chat list} $pins {
            if {![$self Movable $chat] || ![llength $list]} continue
            set items [lmap p $list {
                Json obj id [Json str [dict get $p id]] at [dict getdef $p at 0] \
                    also [Json arr [lmap a [dict getdef $p also {}] {Json str $a}]]
            }]
            dict set out pins/$chat [list [Json arr $items] $ts]
        }
        dict set Run lists pins $ts
        dict merge [$self Gone pins/* $ts $out] $out
    }

    proc ParsePins {text} {
        set n [::tacky::core::xml::parse $text]
        if {[dict get $n tag] ne "pins"} { error "not pins" }
        set out {}
        xsearch $n chat -script c {
            set jid [xsearch $c -get @jid]
            set list {}
            xsearch $c message -script m {
                set id [xsearch $m -get @id]
                if {$id eq ""} continue
                set at 0
                catch {set at [clock scan [xsearch $m -get @at] -format "%Y-%m-%dT%H:%M:%SZ" -gmt 1]}
                set also [lrange [lmap a [xsearch $m also] {xsearch $a -get @id}] 0 3]
                lappend list [dict create id $id at $at also $also]
            }
            dict set out $jid $list
        }
        return $out
    }

    # Chat styles: the newest whole list (as the pins); the publish flag on
    # its own stamp.
    method Styles {} {
        set ts 0
        set styles {}
        set pts 0
        set on ""
        if {[dict get $Run local]} {
            set ts [$client setting get -key chatsync_styles_ts]
            if {![string is entier -strict $ts]} { set ts 0 }
            set styles [$client setting get -key chatsync_styles]
            if {[catch {dict size $styles}]} { set styles {} }
            set pts [$client setting get -key chatsync_style_publish_ts]
            set on [$client setting get -key chatsync_style_publish]
            if {![string is entier -strict $pts]} { set pts 0 }
        }
        foreach node [dict get $MOVED chatstyle] {
            foreach r [$self Opened $node] {
                lassign $r rts text
                if {[catch {ParseStyles $text} rs]} {
                    $self ItemFailed $node dead
                    continue
                }
                if {$rts <= $ts} continue
                set ts $rts
                set styles $rs
            }
        }
        set out {}
        if {[$self Newer styles $ts]} {
            dict for {chat style} $styles {
                set key [expr {$chat eq "" ? "chatstyle" : "chatstyle/$chat"}]
                if {$chat ne "" && ![$self Movable $chat]} continue
                dict set out $key [list [StyleJson $style] $ts]
            }
            dict set Run lists styles $ts
            set out [dict merge [$self Gone chatstyle/* $ts $out] [$self Gone chatstyle $ts $out] $out]
        }
        foreach r [$self Opened https://ns.another.im/style-publish/0] {
            lassign $r rts text
            if {[catch {::tacky::core::xml::parse $text} n] || [set v [xsearch $n -get @on]] ni {0 1}} {
                $self ItemFailed https://ns.another.im/style-publish/0 dead
                continue
            }
            if {$rts <= $pts} continue
            set pts $rts
            set on $v
        }
        if {[$self Newer publish $pts] && $on in {0 1}} {
            dict set out style-publish [list [Json obj on [expr {$on ? "true" : "false"}]] $pts]
            dict set Run lists publish $pts
        }
        return $out
    }

    proc ParseStyles {text} {
        set n [::tacky::core::xml::parse $text]
        if {[dict get $n tag] ne "styles"} { error "not styles" }
        set out {}
        xsearch $n chat -script c {
            set jid [xsearch $c -get @jid]
            if {[dict exists $out $jid]} continue
            set style {}
            foreach k {wallpaper accent dim blur color label look} {
                set v [xsearch $c -get @$k]
                if {$v ne ""} { dict set style $k $v }
            }
            set img [lindex [xsearch $c image] 0]
            if {$img ne ""} {
                set i {}
                foreach k {url type size width height hash} { dict set i $k [xsearch $img -get @$k] }
                dict set style image $i
            }
            if {[dict size $style]} { dict set out $jid $style }
        }
        return $out
    }

    proc StyleJson {style} {
        set fields {}
        foreach k {wallpaper accent color label look} {
            if {[dict exists $style $k]} { lappend fields $k [Json str [dict get $style $k]] }
        }
        foreach k {dim blur} {
            if {[dict exists $style $k] && [string is double -strict [dict get $style $k]]} {
                lappend fields $k [dict get $style $k]
            }
        }
        if {[dict exists $style image]} {
            set img [dict get $style image]
            set i {}
            foreach k {url type hash} { lappend i $k [Json str [dict getdef $img $k ""]] }
            foreach k {size width height} {
                set v [dict getdef $img $k 0]
                lappend i $k [expr {[string is entier -strict $v] ? $v : 0}]
            }
            lappend fields image [Json obj {*}$i]
        }
        Json obj {*}$fields
    }

    # The tags list (the installation's, tags.tcl) merged with each node's,
    # as workspaces.
    method Tags {} {
        set backend [$client cget -owner]
        if {[info commands $backend] eq "" || [catch {$backend tags ts}]} { return {} }
        if {![dict get $Run local]} {
            set read 0
            foreach node [dict get $MOVED tags] {
                if {[dict exists $Run nodes $node items]} { set read 1 }
            }
            if {!$read} { return {} }
        }
        foreach node [dict get $MOVED tags] {
            foreach r [$self Opened $node] {
                lassign $r ts text
                if {[catch {$backend tags applyRemote $ts $text ""}]} { $self ItemFailed $node dead }
            }
        }
        set st [$backend tags exportState]
        if {[dict get $st ts] <= 0} { return {} }
        set ws [lmap t [dict get $st custom] {
            set id [dict get $t id]
            Json obj id [Json str $id] name [Json str [dict get $t name]] \
                filter [::tacky::core::wire::jsonify to_json [dict get $t filter] tag_filter] \
                ts [dict getdef [dict get $st stamps] $id [dict get $st ts]]
        }]
        set removed [lmap {id at} [dict get $st removed] { Json obj id [Json str $id] ts $at }]
        set gone [lmap k [dict get $st gone] {
            Json obj key [Json str $k] ts [dict getdef [dict get $st gone_ts] $k 0]
        }]
        set value [Json obj enabled [expr {[dict get $st enabled] ? "true" : "false"}] \
            enabled_ts [dict get $st switch_ts] workspaces [Json arr $ws] \
            removed [Json arr $removed] gone [Json arr $gone]]
        dict create workspaces [list $value [dict get $st ts]]
    }

    # -- 2b. the profile's shared items ------------------------------------------

    # {key meta audience bytes type hash} for our profile style and cover:
    # what this device keeps of them, else what our public nodes hold; the
    # image's bytes as kept here, else as its old data node holds them
    # (hash: the SHA-1 the old item names, "" for no image).
    method ProfileItems {} {
        set out {}
        set own [$client bare]
        set st [$client store]
        set acc [$client account_id]
        set ps [$st module_get_text $acc profilestyle_meta $own]
        if {[catch {dict size $ps}]} { set ps {} }
        if {![dict size $ps]} { set ps [$self RemoteProfileStyle] }
        if {[dict size $ps] && ([dict getdef $ps accent ""] ne "" || [dict getdef $ps background ""] ne ""
                || [dict getdef $ps wallpaper ""] ne "")} {
            set aud [expr {[dict getdef $ps access public] eq "private" ? "whitelist" : "open"}]
            set w [dict getdef $ps wallpaper ""]
            set bytes ""
            set type ""
            set h ""
            if {$w ne "" && [catch {dict get $w hash} h]} { set h "" }
            if {$h ne ""} {
                set bytes [$st module_get $acc profilestyle_data $h]
                if {$bytes eq ""} { set bytes [dict getdef $ps bytes_remote ""] }
                if {$bytes eq ""} { set bytes [$self RemoteBytes https://ns.another.im/profile-style/0#wallpaper $h] }
                set type [dict getdef $w type image/jpeg]
            }
            lappend out [list profile-style $ps $aud $bytes $type $h]
        }
        set cv [$st module_get_text $acc cover_meta $own]
        if {[catch {dict size $cv}]} { set cv {} }
        if {![dict size $cv]} { set cv [$self RemoteCover] }
        if {[dict size $cv] && [dict getdef $cv hash ""] ne ""} {
            set h [dict get $cv hash]
            set bytes [$st module_get $acc cover_data $h]
            if {$bytes eq ""} { set bytes [dict getdef $cv bytes_remote ""] }
            if {$bytes eq ""} { set bytes [$self RemoteBytes https://ns.another.im/cover/0#data $h] }
            lappend out [list cover $cv [$self CoverAudience] $bytes [dict getdef $cv type image/jpeg] $h]
        }
        return $out
    }

    # The cover's audience as its old nodes had it: the profile's visibility
    # gave them access model open (basic, public) or presence (vcard
    # set_visibility, the cover module of 1.2).
    method CoverAudience {} {
        if {[catch {$client vcard visibility} v]} { return presence }
        expr {$v in {basic public} ? "open" : "presence"}
    }

    method RemoteProfileStyle {} {
        set rec [dict getdef [dict get $Run nodes] https://ns.another.im/profile-style/0 {}]
        set it [lindex [dict getdef $rec items {}] 0]
        if {$it eq ""} { return {} }
        set s [lindex [xsearch $it style] 0]
        if {$s eq ""} { return {} }
        set ps [dict create accent [xsearch $s -get @accent] access [xsearch $s -get @access] \
            background [xsearch $s -get @background]]
        set w [lindex [xsearch $s wallpaper] 0]
        if {$w ne ""} {
            set h [xsearch $w -get @id]
            dict set ps wallpaper [dict create hash $h type [xsearch $w -get @type] \
                width [xsearch $w -get @width] height [xsearch $w -get @height]]
            dict set ps bytes_remote [$self RemoteBytes https://ns.another.im/profile-style/0#wallpaper $h]
        }
        return $ps
    }

    method RemoteCover {} {
        set rec [dict getdef [dict get $Run nodes] https://ns.another.im/cover/0#metadata {}]
        set it [lindex [dict getdef $rec items {}] 0]
        if {$it eq ""} { return {} }
        set info [lindex [xsearch $it metadata info] 0]
        if {$info eq ""} { return {} }
        set h [xsearch $info -get @id]
        dict create hash $h type [xsearch $info -get @type] width [xsearch $info -get @width] \
            height [xsearch $info -get @height] \
            bytes_remote [$self RemoteBytes https://ns.another.im/cover/0#data $h]
    }

    # The bytes of item $id of a data node we read, checked against its SHA-1.
    method RemoteBytes {node id} {
        set rec [dict getdef [dict get $Run nodes] $node {}]
        foreach it [dict getdef $rec items {}] {
            if {[xsearch $it -get @id] ne $id} continue
            if {[catch {binary decode base64 [xsearch $it data -get body]} b]} { return "" }
            if {[::sha1::sha1 -hex $b] ne $id} { return "" }
            return $b
        }
        return ""
    }

    method NextShared {serial} {
        if {![$self Live $serial]} return
        set queue [dict get $Run profile]
        if {![llength $queue]} {
            # A bucket not readable here holds the store's writes back for
            # up to the store's grace (sync.tcl UNREAD_GRACE_MS): waited
            # through, else the move would give up every session.
            $self WaitQuiet $serial [expr {[tacky::clock milliseconds] + $::tacky_syncmigrate::QUIET_LIMIT_MS
                + $::tacky_sync::UNREAD_GRACE_MS}]
            return
        }
        dict set Run profile [lrange $queue 1 end]
        lassign [lindex $queue 0] key meta aud bytes type named
        if {$type ni {image/png image/jpeg image/webp image/gif}} { set type application/octet-stream }
        # An image named whose bytes are not here, or are more than a shared
        # item's may be: the item is not published without its image, and
        # its old nodes stay (the host publishes one that fits).
        if {$named ne "" && ($bytes eq "" || [string length $bytes] > $::tacky_shared::PUBLISH_MAX)} {
            jlog inform "sync migrate: the $key's image is [expr {$bytes eq "" ? "not here" : "[string length $bytes] bytes"}]; not shared, its old nodes kept"
            $self NotShared $key
            $self NextShared $serial
            return
        }
        if {$bytes ne ""} {
            $client shared put_blob -data $bytes -type $type -audience $aud \
                -command [mymethod OnBlobUp $serial $key $meta $aud] \
                -onerror [mymethod OnSharedFailed $serial $key]
        } else {
            $self OnBlobUp $serial $key $meta $aud ""
        }
    }

    method OnBlobUp {serial key meta aud blob} {
        if {![$self Live $serial]} return
        set hash [expr {$blob eq "" ? "" : [dict get $blob hash]}]
        if {$key eq "profile-style"} {
            set f {}
            foreach k {accent background} {
                if {[dict getdef $meta $k ""] ne ""} { lappend f $k [Json str [dict get $meta $k]] }
            }
            if {$hash ne ""} { lappend f wallpaper [Json str $hash] }
            set value [Json obj {*}$f]
        } else {
            set f {}
            if {$hash ne ""} { lappend f image [Json str $hash] }
            foreach k {width height} {
                set v [dict getdef $meta $k ""]
                if {[string is entier -strict $v]} { lappend f $k $v }
            }
            set value [Json obj {*}$f]
        }
        set blobs [expr {$hash eq "" ? {} : [list $hash]}]
        $client shared publish -key $key -value $value -audience $aud -blobs $blobs \
            -command [mymethod OnSharedUp $serial $key] -onerror [mymethod OnSharedFailed $serial $key]
    }

    method OnSharedUp {serial key item} {
        if {![$self Live $serial]} return
        dict incr Run moved
        dict lappend Run shared $key
        $self NextShared $serial
    }

    method OnSharedFailed {serial key msg} {
        if {![$self Live $serial]} return
        jlog inform "sync migrate: the $key could not be shared: $msg"
        $self NotShared $key
        $self NextShared $serial
    }

    # A shared item not published: its old nodes stay, its key is told.
    method NotShared {key} {
        dict lappend Run profile_failed $key
        dict lappend Run unmoved $key
    }

    # -- 3. reading back -----------------------------------------------------

    # The store gone quiet (everything up), or given up at $deadline (ms).
    method WaitQuiet {serial deadline} {
        if {![$self Live $serial]} return
        if {![$client sync quiet]} {
            if {[tacky::clock milliseconds] > $deadline} {
                jlog inform "sync migrate: the store did not go up in time; tried again at the next connect"
                set Run ""
                return
            }
            set QuietToken [tacky::clock after [expr {max(10, $::tacky_syncmigrate::QUIET_MS)}] \
                [mymethod WaitQuiet $serial $deadline]]
            return
        }
        $client sync verify [dict get $Run check] [mymethod OnVerified $serial]
    }

    method OnVerified {serial ok} {
        if {![$self Live $serial]} return
        # A newer entry written before the move was seen, which this device
        # merged the moved value into: up first, then read back again.
        if {$ok eq "again" && [dict incr Run rounds] <= $::tacky_syncmigrate::VERIFY_ROUNDS} {
            $self WaitQuiet $serial [expr {[tacky::clock milliseconds] + $::tacky_syncmigrate::QUIET_LIMIT_MS
                + $::tacky_sync::UNREAD_GRACE_MS}]
            return
        }
        if {$ok ne "1"} {
            jlog inform "sync migrate: the store did not read back whole; the old nodes stay"
            set Run ""
            return
        }
        $client shared refresh -jid [$client bare] -command [mymethod OnSharedRead $serial]
    }

    method OnSharedRead {serial items} {
        if {![$self Live $serial]} return
        set have [lmap i $items {dict get $i key}]
        set notOk [dict getdef $Run profile_failed {}]
        foreach key [dict getdef $Run shared {}] {
            if {$key ni $have} { lappend notOk $key }
        }
        # Tried again: the old nodes go once we have the item (whoever
        # published it).
        if {[dict get $Run mode] ne "all"} {
            foreach key [dict keys $PROFILE_NODES] {
                if {$key ni $have} { lappend notOk $key }
            }
        }
        $self Delete $serial $notOk
    }

    # -- 4. deleting ---------------------------------------------------------

    # $notOk: the shared items' keys whose old nodes stay. A node left is
    # tried again at a later session (`retry`: a read that failed, an item
    # another device may open, an entry the store refused, a shared item
    # not there yet, a kept list's 1.3 node still empty, a delete refused),
    # or kept as it is for good (an item nobody can open or parse): never
    # deleted either way.
    method Delete {serial notOk} {
        set nodes [dict get $Run nodes]
        set del {}
        set retry {}
        set kept {}
        dict for {name pair} $MOVED {
            foreach node $pair {
                if {$node eq ""} continue
                set rec [dict getdef $nodes $node {}]
                switch -- [dict getdef $rec status absent] {
                    absent { continue }
                    error { lappend retry $node; continue }
                }
                if {[dict getdef $rec wait 0] > 0} {
                    lappend retry $node
                } elseif {[dict getdef $rec dead 0] > 0} {
                    lappend kept $node
                } else {
                    lappend del $node
                }
            }
        }
        dict for {key pair} $PROFILE_NODES {
            foreach node $pair {
                if {[dict getdef [dict getdef $nodes $node {}] status absent] ne "present"} continue
                if {$key ni $notOk} { lappend del $node } else { lappend retry $node }
            }
        }
        dict for {old new} $KEPT {
            if {[dict getdef [dict getdef $nodes $old {}] status absent] ne "present"} continue
            set n [dict getdef $nodes $new {}]
            if {[dict getdef $n status absent] eq "present" && [llength [dict get $n items]]} {
                lappend del $old
            } else {
                lappend retry $old
            }
        }
        foreach node $DEAD {
            if {[dict getdef [dict getdef $nodes $node {}] status absent] eq "present"} { lappend del $node }
        }
        dict set Run retry $retry
        dict set Run left [concat $retry $kept]
        dict set Run todo [llength $del]
        if {![llength $del]} {
            $self Finish $serial
            return
        }
        foreach node $del {
            $client pubsub delete -node $node -command [mymethod OnDeleted $serial $node 1] \
                -onerror [mymethod OnDeleteFailed $serial $node]
        }
    }

    method OnDeleteFailed {serial node msg} {
        $self OnDeleted $serial $node [string match *item-not-found* $msg] ""
    }

    method OnDeleted {serial node ok args} {
        if {![$self Live $serial]} return
        if {$ok} {
            dict lappend Run deleted $node
        } else {
            dict lappend Run left $node
            dict lappend Run retry $node
        }
        dict incr Run todo -1
        if {[dict get $Run todo] == 0} { $self Finish $serial }
    }

    # The account's move is done once it went through, whatever it left:
    # the marker is written, the nodes to try again kept beside it
    # (tacky/migrate-left), which only a later session's retry reads.
    method Finish {serial} {
        set r $Run
        set Run ""
        set now [tacky::clock microseconds]
        set dev [$client sync Dev]
        if {[dict get $r mode] eq "all"} {
            if {![$self Done]} { catch {$client sync put tacky migrated {{"v":1}} $now $dev} }
            $self SetLocalDone
            # `migrated` from now on, kept (sync Migrated).
            catch {$client sync Migrated}
        }
        set retry [lsort -unique [dict get $r retry]]
        # A retry tried only the nodes due: the others stay as they were.
        set ran [expr {[dict get $r mode] eq "all" ? $retry : [dict get $r only]}]
        if {[dict get $r mode] ne "all"} {
            set retry [lsort -unique [concat $retry [lmap n [$self LeftNodes] {
                if {$n in $ran} continue
                set n
            }]]]
        }
        $self SetLeft $retry
        $self Backoff $ran $retry
        set unmoved [lsort -unique [dict getdef $r unmoved {}]]
        # A retry that changed nothing says nothing.
        if {[dict get $r mode] ne "all" && ![dict get $r moved] && ![llength [dict get $r deleted]]} return
        $client emit sync <Migrated> -moved [dict get $r moved] -deleted [dict get $r deleted] \
            -left [dict get $r left] -unmoved $unmoved
        jlog inform "sync migrate: [dict get $r moved] moved, [llength [dict get $r deleted]] old node(s) deleted,\
            [llength [dict get $r left]] left"
    }

    # tacky/migrate-left as $nodes (a tombstone for none), when it changes.
    method SetLeft {nodes} {
        set nodes [lsort -unique $nodes]
        if {$nodes eq [lsort -unique [$self LeftNodes]]} return
        set now [tacky::clock microseconds]
        set dev [$client sync Dev]
        if {[llength $nodes]} {
            catch {$client sync put tacky migrate-left [Json arr [lmap n $nodes {Json str $n}]] $now $dev}
        } else {
            catch {$client sync put tacky migrate-left "" $now $dev 1}
        }
    }

    # -- JSON ----------------------------------------------------------------

    proc Json {kind args} {
        switch -- $kind {
            str {
                set s [lindex $args 0]
                set out "\""
                foreach ch [split $s ""] {
                    scan $ch %c c
                    switch -- $ch {
                        "\"" { append out "\\\"" }
                        "\\" { append out "\\\\" }
                        default {
                            if {$c < 0x20} { append out [format "\\u%04x" $c] } else { append out $ch }
                        }
                    }
                }
                return "$out\""
            }
            obj {
                set parts {}
                foreach {k v} $args { lappend parts "[Json str $k]:$v" }
                return "\{[join $parts ,]\}"
            }
            arr { return "\[[join [lindex $args 0] ,]\]" }
        }
    }
}

namespace eval ::tacky_syncmigrate {
    # The wait between looks at the store before it is read back.
    variable QUIET_MS 250
    # How long the store may take to go up before the move gives up for
    # this session, past the store's grace for an unreadable bucket
    # (tacky_sync::UNREAD_GRACE_MS).
    variable QUIET_LIMIT_MS 60000
    # 0 keeps the move from running (a suite of the store alone).
    variable ENABLED 1
    # Reading back again after a merge into a newer early entry (sync
    # verify `again`), at most this many times a run.
    variable VERIFY_ROUNDS 3
    # The backoff of a left node: tried again at the next session after the
    # first try, then this long after, doubling up to RETRY_MAX_MS; given up
    # on this device after RETRY_TRIES tries (some ten days at the least).
    variable RETRY_FIRST_MS 3600000
    variable RETRY_MAX_MS [expr {7 * 86400 * 1000}]
    variable RETRY_TRIES 10
}
