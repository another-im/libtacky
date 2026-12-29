# tacky_shared - items shared with contacts (https://ns.another.im/shared/0,
# docs/protocol/sync-0.md section 5): a host's value under a key -- a
# profile style, a cover -- published in a PEP node per audience, the bytes
# it names beside it in that audience's data node under their SHA-256, as
# XEP-0084 keeps an avatar. libtacky never reads a value.
#
#   https://ns.another.im/shared/0/<audience>        the items (+notify)
#   https://ns.another.im/shared/0/<audience>#data   the bytes, id = hash
#   audience: open | presence | roster | whitelist (the node's
#   pubsub#access_model, sent in publish-options on every publish)
#
#   <item id='KEY'>
#     <shared xmlns='https://ns.another.im/shared/0' ts='US' type='MIME'>
#       <value>TEXT</value>
#       <blob hash='HEX' bytes='N' type='MIME'/> ...
#     </shared>
#   </item>
#   <item id='HEX'><data xmlns='https://ns.another.im/shared/0#data'>B64</data></item>
#
# Everyone's items are kept per JID and key (module state `shared`), the
# bytes once per hash (`shared_data`) while an item names them. A contact's
# bytes are fetched only while the host shows the contact (`visible`), our
# own always but for the keys starting `saved.` (LAZY_PREFIX, since 1.4.0:
# the parts of saved GIFs and apps, sync-0.md section 7.1), whose bytes
# are fetched only when the host asks (`fetch`). An event is taken from our own account or a roster contact
# (pubsub -contacts); a node a contact's event names is read whole once a
# session, since a server sends only a node's last item on presence.
#
# Profile styles: the installation setting profile_styles at 0 (client.tcl
# ProfileStylesChanged) leaves everyone's items but our own alone: no
# +notify of any audience in our caps, a contact's event, node or bytes
# neither asked nor kept (refresh of a contact answers its empty list
# unasked), and turning it off drops every contact's item kept and the
# bytes only they named, each told as <Update> -deleted 1. Our own items
# are read at every <Ready> as ever. On again: +notify back, and the
# server's notifications bring the contacts' items.
#
# Tacky API (the schema's module shared): put_blob publish retract get list
# blob fetch visible invisible refresh audience set_audience; events <Update>
# <Blob> <Failed>.

tacky::type tacky_shared {
    option -client -readonly yes

    typevariable BASE https://ns.another.im/shared/0
    typevariable NS_DATA https://ns.another.im/shared/0#data
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable NS_OWNER http://jabber.org/protocol/pubsub#owner
    typevariable AUDIENCES {open presence roster whitelist}
    # The affiliations that let one read a whitelist node (XEP-0060 4.1).
    typevariable READERS {owner publisher member}
    typevariable MODULE shared
    typevariable DATA_MODULE shared_data
    typevariable MAX_VALUE 16384
    typevariable MAX_BLOBS 4
    # The largest bytes we publish (a data item's stanza under 100 KiB),
    # and the largest we keep of anyone's.
    typevariable PUBLISH_MAX 73728
    typevariable KEEP_MAX 1048576
    typevariable BLOB_TYPES {image/png image/jpeg image/webp image/gif application/octet-stream}
    # Our own keys whose bytes wait for the host's `fetch`, and its bounds:
    # hashes a call, and hashes a request asks of one data node.
    # The most distinct items we put in one audience's data node: under
    # ejabberd's default max_items_node (1000), past which the server drops
    # the oldest items without a word. A deployment wanting more raises
    # mod_pubsub's max_items_node; this stays conservative.
    typevariable DATA_NODE_MAX 900
    # A blob put here that no item names is retracted after the next
    # publish or retraction of ours (Sweep), or, when none comes, at the
    # first sign-in at least STALE_PUT_S after it went up (SweepStale): an
    # item no host ever published does not hold its place for good.
    typevariable STALE_PUT_S 3600
    typevariable LAZY_PREFIX saved.
    typevariable FETCH_MAX 64
    typevariable FETCH_BATCH 8

    variable client
    # The installation's profile_styles (ProfileStyles): 0 leaves every
    # item but ours alone.
    variable Styles 1
    # jid -> 1 for the JIDs the host shows.
    variable Visible {}
    # {jid hash} -> 1 for a fetch on its way.
    variable Asked {}
    # hash -> tokens of the `fetch` calls waiting for it (a fetch on its
    # way, deduplicated across calls); token -> {left N fetched L missing L
    # command C} (FetchCalls).
    variable Lazy {}
    # Audience -> hash -> 1 for the blobs put_blob sent and the server has
    # not answered yet: counted against DATA_NODE_MAX like the held ones,
    # so puts side by side cannot pass it together. Released by the answer
    # (OnBlobPublished, whatever it says), a send that throws, or the
    # session's end (<Disconnect>).
    variable PutsInFlight {}
    variable FetchCalls {}
    variable FetchSerial 0
    # {jid audience} -> 1 once read whole this session.
    variable ReadNodes {}
    # Audience -> how this session's read of our own item node of it went
    # (OnNodeRead): ok (a complete result), absent (item-not-found: no
    # node) or failed (any other error, a timeout, the stream's end, a
    # page short of the count the server gave). Emptied at <Ready> and
    # whenever the stream goes; SweepStale runs on it alone.
    variable OwnReads {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set Styles [$client profileStyles]
        foreach aud $AUDIENCES {
            $client pubsub handler $BASE/$aud -contacts [mymethod OnEvent $aud]
            $client pubsub old $BASE/$aud contacts
            if {$Styles} { $client caps addFeature $BASE/$aud+notify }
        }
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self <Interrupted> [mymethod OnDown]
    }

    destructor {
        foreach aud $AUDIENCES { catch {$client pubsub unhandler $BASE/$aud} }
        catch {$client bus unsubscribe $self}
    }

    proc Node {aud} { return $::tacky_shared::BASE/$aud }
    proc DataNode {aud} { return $::tacky_shared::BASE/$aud#data }

    method Own {} { $client bare }

    # Whether $jid's items are left alone: profile styles off and $jid not
    # our own.
    method Ignored {jid} { expr {!$Styles && $jid ne [$self Own]} }

    # profile_styles flipped (client.tcl ProfileStylesChanged, which sends
    # our presence once after): +notify of every audience in or out of our
    # caps; off, every contact's item kept goes, with the bytes no item of
    # ours names, each told as <Update> -deleted 1.
    method ProfileStyles {on} {
        set Styles [expr {!!$on}]
        foreach aud $AUDIENCES {
            if {$Styles} {
                $client caps addFeature $BASE/$aud+notify
            } else {
                $client caps removeFeature $BASE/$aud+notify
            }
        }
        if {$Styles} return
        set own [$self Own]
        dict for {k _} $ReadNodes {
            if {[lindex $k 0] ne $own} { dict unset ReadNodes $k }
        }
        dict for {k _} $Asked {
            if {[lindex $k 0] ne $own} { dict unset Asked $k }
        }
        set gone {}
        set hashes {}
        foreach {k v} [[$self Store] module_prefix [$self Acc] $MODULE "i:"] {
            set at [string first \x00 $k]
            if {$at < 0} continue
            set jid [string range $k 2 [expr {$at - 1}]]
            if {$jid eq $own} continue
            set key [string range $k [expr {$at + 1}] end]
            lappend gone $jid $key
            set t [encoding convertfrom utf-8 $v]
            if {![catch {dict size $t}]} {
                foreach b [dict getdef $t blobs {}] { lappend hashes [dict get $b hash] }
            }
        }
        foreach {jid key} $gone { $self PutItem $jid $key "" }
        $self ReleaseBytes $hashes
        foreach {jid key} $gone { $self Tell $jid $key "" }
    }
    method Store {} { $client store }
    method Acc {} { $client account_id }

    method OnReady {args} {
        set ReadNodes {}
        set Asked {}
        set OwnReads {}
        if {![catch {$client anonymous} anon] && $anon} return
        # Our own items, as every device of ours keeps them; then the blobs
        # put here long ago that none of them names.
        $self Refresh [$self Own] [mymethod SweepStale]
    }

    # The blobs put here at least STALE_PUT_S ago (or at a time not
    # recorded, put by a build before this) that no item of ours names:
    # retracted, so a put whose item never came does not hold a place of
    # the data node for good. Run once our own nodes are read, and only
    # when every one of those reads this session was complete and
    # successful (OwnReads): after an error, a timeout, the stream's end
    # mid-read or a short page the items held may lack ones the server
    # has, and nothing is swept (the next <Ready> tries again). An
    # audience whose item node the server says is absent is read empty,
    # but its data node is never swept on that alone, and when this device
    # published items there before (Meta published, audience -> 1) the absence is taken
    # for a failed read and nothing is swept anywhere.
    #
    # Only hashes this device put (Meta blobs) are ever retracted, so a
    # blob another device of ours put and named is never touched. The
    # window left: this device put H over STALE_PUT_S ago and never named
    # it, and another device is putting the same bytes H right now and has
    # not published its item yet; its item would then name bytes gone.
    # Saved items' parts and pictures are sealed under a fresh key each,
    # so two devices never put the same hash for them; only a plain blob
    # (a profile style's or a cover's image) can meet it.
    method SweepStale {args} {
        set skip {}
        set published [$self Meta published]
        foreach aud $AUDIENCES {
            set st [dict getdef $OwnReads $aud ""]
            if {$st eq "ok"} continue
            if {$st eq "absent" && ![dict exists $published $aud]} { lappend skip $aud; continue }
            jlog inform "shared: no sweep of unnamed blobs this session: our $aud node was not read whole ($st)"
            return
        }
        set named {}
        dict for {key item} [$self Items [$self Own]] {
            foreach b [dict get $item blobs] { dict set named [list [dict get $item audience] [dict get $b hash]] 1 }
        }
        set puts [$self Meta puts]
        set before [expr {[tacky::clock seconds] - $STALE_PUT_S}]
        set m [$self Meta blobs]
        set dropped {}
        dict for {aud hashes} $m {
            set keep {}
            foreach h $hashes {
                if {$aud in $skip || [dict exists $named [list $aud $h]]
                        || [dict getdef $puts $h 0] > $before} {
                    lappend keep $h
                    continue
                }
                lappend dropped $h
                $client pubsub retract -node [DataNode $aud] -id $h -command [list apply {{r} {}}] \
                    -onerror [mymethod BlobRetractFailed $h]
            }
            dict set m $aud $keep
        }
        if {[llength $dropped]} {
            $self PutMeta blobs $m
            foreach h $dropped { dict unset puts $h }
            $self PutMeta puts $puts
            $self ReleaseBytes $dropped
        }
    }

    # The session's end: its requests are over, so what was on its way
    # holds no place any more (an interruption a resume may bridge keeps
    # them).
    method OnDisconnect {args} {
        set PutsInFlight {}
        # Every fetch still waiting is answered (the iq layer's failAll
        # does so first, as a rule): what it has not got is missing.
        foreach h [dict keys $Lazy] { $self Settle $h 0 }
        $self OnDown {*}$args
    }

    method OnDown {args} {
        set ReadNodes {}
        set Asked {}
        # A read on its way when the stream went is no read: no sweep this
        # session (SweepStale).
        set OwnReads {}

        # A fetch on its way when the stream went is answered by the iq's
        # own refusal (OnFetched, missing); nothing more here.
    }

    # -- the cache ---------------------------------------------------------

    method Item {jid key} {
        set t [[$self Store] module_get_text [$self Acc] $MODULE "i:$jid\x00$key"]
        if {$t eq "" || [catch {dict size $t}]} { return "" }
        return $t
    }

    method Items {jid} {
        set out {}
        foreach {k v} [[$self Store] module_prefix [$self Acc] $MODULE "i:$jid\x00"] {
            set t [encoding convertfrom utf-8 $v]
            if {[catch {dict size $t}]} continue
            dict set out [string range $k [string length "i:$jid\x00"] end] $t
        }
        return $out
    }

    method PutItem {jid key item} {
        set acc [$self Acc]
        if {$item eq ""} {
            set op [::tacky::core::storage::op_module_delete $acc $MODULE "i:$jid\x00$key"]
        } else {
            set op [::tacky::core::storage::op_module_put_text $acc $MODULE "i:$jid\x00$key" $item]
        }
        catch {[$self Store] commit [list $op]}
    }

    method Meta {key} {
        set t [[$self Store] module_get_text [$self Acc] $MODULE "m:$key"]
        if {[catch {dict size $t}]} { return {} }
        return $t
    }

    method PutMeta {key value} {
        catch {[$self Store] commit [list [::tacky::core::storage::op_module_put_text [$self Acc] \
            $MODULE "m:$key" $value]]}
    }

    method HasBytes {hash} {
        expr {[[$self Store] module_get [$self Acc] $DATA_MODULE $hash] ne ""}
    }

    method PutBytes {hash bytes} {
        catch {[$self Store] commit [list [::tacky::core::storage::op_module_put [$self Acc] \
            $DATA_MODULE $hash $bytes]]}
    }

    # Bytes no cached item names any more go.
    method ReleaseBytes {hashes} {
        if {![llength $hashes]} return
        set named {}
        foreach {k v} [[$self Store] module_prefix [$self Acc] $MODULE "i:"] {
            set t [encoding convertfrom utf-8 $v]
            if {[catch {dict size $t}]} continue
            foreach b [dict getdef $t blobs {}] { dict set named [dict get $b hash] 1 }
        }
        set ops {}
        foreach h [lsort -unique $hashes] {
            if {![dict exists $named $h]} {
                lappend ops [::tacky::core::storage::op_module_delete [$self Acc] $DATA_MODULE $h]
            }
        }
        if {[llength $ops]} { catch {[$self Store] commit $ops} }
    }

    method View {jid key item} {
        if {$item eq ""} {
            return [dict create jid $jid key $key exists 0 value "" type "" ts 0 audience "" blobs {}]
        }
        set blobs [lmap b [dict get $item blobs] {
            dict set b cached [$self HasBytes [dict get $b hash]]
        }]
        dict create jid $jid key $key exists 1 value [dict get $item value] type [dict get $item type] \
            ts [dict get $item ts] audience [dict get $item audience] blobs $blobs
    }

    method Tell {jid key item} {
        $client emit shared <Update> -jid $jid -key $key -deleted [expr {$item eq ""}] \
            -item [$self View $jid $key $item]
    }

    # -- validation ------------------------------------------------------------

    proc ValidKey {key} { regexp {^[a-z0-9][a-z0-9._-]{0,63}$} $key }
    proc ValidHash {h} { regexp {^[0-9a-f]{64}$} $h }

    proc ValidValue {value} {
        if {[string length [encoding convertto utf-8 $value]] > 16384} { return 0 }
        expr {![regexp {[\x00-\x08\x0b\x0c\x0e-\x1f￾￿]} $value]}
    }

    proc Audience {aud} {
        if {$aud eq ""} { return presence }
        if {$aud ni $::tacky_shared::AUDIENCES} {
            return -level 2 -code error -errorcode {TACKY SHARED BAD_AUDIENCE} \
                "shared: -audience must be open, presence, roster or whitelist, not \"$aud\""
        }
        return $aud
    }

    # Lower-cased, which also makes it a string: a byte array from `binary
    # encode` would be bound to SQLite as a BLOB, and a key is TEXT.
    proc Hex {bytes} { string tolower [binary encode hex [::tacky::crypto::digest sha-256 $bytes]] }

    # The item of a <shared/> payload, or "" when it is none.
    proc Parse {payload aud} {
        if {$payload eq "" || [dict get $payload tag] ne "shared" || [dict get $payload ns] ne $::tacky_shared::BASE} {
            return ""
        }
        set ts [xsearch $payload -get @ts]
        if {![::tacky::xmpp::isint $ts] || $ts < 0} { set ts 0 }
        set type [xsearch $payload -get @type]
        if {$type eq ""} { set type application/json }
        if {[string length $type] > 128 || [regexp {[\s;]} $type]} { return "" }
        set value [xsearch $payload value -get body]
        if {![ValidValue $value]} { return "" }
        set blobs {}
        xsearch $payload blob -script bn {
            if {[llength $blobs] >= 4} break
            set h [xsearch $bn -get @hash]
            set n [xsearch $bn -get @bytes]
            set t [xsearch $bn -get @type]
            if {![ValidHash $h] || ![::tacky::xmpp::isint $n] || $n < 0 || $n > 1048576} continue
            if {$t ni $::tacky_shared::BLOB_TYPES} { set t application/octet-stream }
            lappend blobs [dict create hash $h bytes $n type $t]
        }
        dict create value $value type $type ts $ts audience $aud blobs $blobs
    }

    # -- incoming --------------------------------------------------------------

    method OnEvent {aud stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        if {$from eq ""} { set from [$self Own] }
        if {[$self Ignored $from]} return
        set ev [lindex [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event] 0]
        if {$ev eq ""} return
        set node [lindex [xsearch $ev items -get @node] 0]
        if {[llength [xsearch $ev purge]] || [llength [xsearch $ev delete]]} {
            $self DropAudience $from $aud
            return
        }
        xsearch $ev items item -script itemNode {
            $self TakeItem $from $aud $itemNode
        }
        xsearch $ev items retract -script rn {
            set key [xsearch $rn -get @id]
            set cur [$self Item $from $key]
            if {$cur ne "" && [dict get $cur audience] eq $aud} {
                $self PutItem $from $key ""
                $self ReleaseBytes [lmap b [dict get $cur blobs] {dict get $b hash}]
                $self Tell $from $key ""
            }
        }
        # The server sends a node's last item alone on presence: the rest is
        # read once a session.
        if {![dict exists $ReadNodes [list $from $aud]] && $from ne [$self Own]} {
            $self ReadNode $from $aud ""
        }
    }

    method TakeItem {jid aud itemNode} {
        if {[$self Ignored $jid]} return
        set key [xsearch $itemNode -get @id]
        if {![ValidKey $key]} return
        set item [Parse [lindex [dict getdef $itemNode children {}] 0] $aud]
        if {$item eq ""} return
        set cur [$self Item $jid $key]
        if {$cur ne ""} {
            # The same key in two audiences: the newer wins.
            if {[dict get $cur audience] ne $aud && [dict get $cur ts] > [dict get $item ts]} return
            if {$cur eq $item} return
        }
        $self PutItem $jid $key $item
        if {$cur ne ""} {
            $self ReleaseBytes [lmap b [dict get $cur blobs] {dict get $b hash}]
        }
        $self Tell $jid $key $item
        $self FetchBlobs $jid $key $item
    }

    method DropAudience {jid aud} {
        dict for {key item} [$self Items $jid] {
            if {[dict get $item audience] ne $aud} continue
            $self PutItem $jid $key ""
            $self ReleaseBytes [lmap b [dict get $item blobs] {dict get $b hash}]
            $self Tell $jid $key ""
        }
    }

    # Read node $aud of $jid whole: its items replace what is cached for that
    # audience. $done {*}CMD when answered.
    method ReadNode {jid aud done} {
        if {[$self Ignored $jid]} {
            if {$done ne ""} { {*}$done }
            return
        }
        dict set ReadNodes [list $jid $aud] 1
        set to [expr {$jid eq [$self Own] ? {} : [list -to $jid]}]
        $client iq request -type get {*}$to -payload [j pubsub -ns $NS_PUBSUB {
            j items -node [Node $aud]
        }] -command [mymethod OnNodeRead $jid $aud $done]
    }

    method OnNodeRead {jid aud done stanza} {
        if {[$self Ignored $jid]} {
            if {$done ne ""} { {*}$done }
            return
        }
        set status failed
        if {[xsearch $stanza -get @type] eq "error"} {
            set cond [::xmpp::client::pte_seal::errorCondition $stanza]
            # No node, or not ours to read (any more): nothing of that audience.
            if {$cond in {item-not-found forbidden not-authorized not-allowed}} {
                $self DropAudience $jid $aud
            }
            if {$cond eq "item-not-found"} { set status absent }
        } else {
            set seen {}
            xsearch $stanza pubsub items item -script itemNode {
                lappend seen [xsearch $itemNode -get @id]
                $self TakeItem $jid $aud $itemNode
            }
            # A page short of the count the server gave (XEP-0059) is part
            # of the node: what it lacks is not taken away.
            set count [xsearch $stanza pubsub set count -get body]
            if {[::tacky::xmpp::isint $count] && $count > [llength $seen]} {
                set status failed
            } else {
                set status ok
                dict for {key item} [$self Items $jid] {
                    if {[dict get $item audience] eq $aud && $key ni $seen} {
                        $self PutItem $jid $key ""
                        $self Tell $jid $key ""
                    }
                }
            }
        }
        if {$jid eq [$self Own]} { dict set OwnReads $aud $status }
        if {$done ne ""} { {*}$done }
    }

    # Every audience node of $jid read; {*}$cmd with its items once all
    # four answered.
    method Refresh {jid cmd} {
        set state [dict create left [llength $AUDIENCES]]
        set token [incr ::tacky_shared::Serial]
        set ::tacky_shared::Pending($token) [llength $AUDIENCES]
        foreach aud $AUDIENCES {
            $self ReadNode $jid $aud [mymethod RefreshPart $token $jid $cmd]
        }
    }

    method RefreshPart {token jid cmd} {
        if {[incr ::tacky_shared::Pending($token) -1] > 0} return
        unset ::tacky_shared::Pending($token)
        if {$cmd ne ""} { {*}$cmd [$self list -jid $jid] }
    }

    # -- the bytes -------------------------------------------------------------

    method FetchBlobs {jid key item} {
        if {[$self Ignored $jid]} return
        if {$jid ne [$self Own] && ![dict exists $Visible $jid]} return
        # Ours under LAZY_PREFIX: only when the host asks (fetch).
        if {$jid eq [$self Own] && [string match $LAZY_PREFIX* $key]} return
        foreach b [dict get $item blobs] {
            set h [dict get $b hash]
            if {[$self HasBytes $h] || [dict exists $Asked [list $jid $h]]} continue
            if {[dict get $b bytes] > $KEEP_MAX} continue
            dict set Asked [list $jid $h] 1
            set aud [dict get $item audience]
            set to [expr {$jid eq [$self Own] ? {} : [list -to $jid]}]
            $client iq request -type get {*}$to -payload [j pubsub -ns $NS_PUBSUB {
                j items -node [DataNode $aud] { j item -id $h }
            }] -command [mymethod OnBytes $jid $h]
        }
    }

    method OnBytes {jid hash stanza} {
        dict unset Asked [list $jid $hash]
        if {[$self Ignored $jid]} return
        if {[xsearch $stanza -get @type] eq "error"} return
        set body ""
        xsearch $stanza pubsub items item -script itemNode {
            if {[xsearch $itemNode -get @id] eq $hash} {
                set body [xsearch $itemNode data -get body]
            }
        }
        if {$body eq "" || [string length $body] > $KEEP_MAX * 4 / 3 + 8} return
        if {[catch {binary decode base64 -strict [string map {"\n" "" "\r" "" " " ""} $body]} bytes]} return
        if {[string length $bytes] > $KEEP_MAX || [Hex $bytes] ne $hash} {
            jlog inform "shared: bytes from $jid dropped: not what their hash names"
            return
        }
        $self PutBytes $hash $bytes
        $client emit shared <Blob> -jid $jid -hash $hash
    }

    # -- what the host asks ------------------------------------------------------

    tackymethod get {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set key [dict getdef $args -key ""]
        $self View $jid $key [$self Item $jid $key]
    }

    tackymethod list {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set out {}
        dict for {key item} [$self Items $jid] { lappend out [$self View $jid $key $item] }
        return $out
    }

    tackymethod blob {args} {
        set h [string tolower [dict getdef $args -hash ""]]
        if {![ValidHash $h]} { return "" }
        [$self Store] module_get [$self Acc] $DATA_MODULE $h
    }

    # fetch -hashes {H ...}: the bytes of our own items' blobs (the ones
    # under LAZY_PREFIX, which nothing fetches unasked; any of ours alike),
    # each from the audience data node of the item naming it, FETCH_BATCH
    # ids a request, checked against its SHA-256 and kept once (<Blob>, as
    # an eager fetch tells it). Answers {fetched {H ...} missing {H ...}}
    # once every hash is settled: fetched the ones held now (held before
    # included, never asked again), missing the ones no item of ours names,
    # the server does not have, or whose bytes are not what the hash names
    # or over KEEP_MAX. A hash already on its way for another call is not
    # asked twice. At most FETCH_MAX hashes a call.
    method fetch {args} {
        set command [dict getdef $args -command ""]
        set hashes [dict getdef $args -hashes {}]
        if {[catch {llength $hashes} n] || $n > $FETCH_MAX} {
            return -code error -errorcode {TACKY SHARED BAD_VALUE} \
                "shared fetch: -hashes is a list of at most $FETCH_MAX SHA-256"
        }
        set want {}
        foreach h $hashes {
            set h [string tolower $h]
            if {![ValidHash $h]} {
                return -code error -errorcode {TACKY SHARED BAD_VALUE} "shared fetch: no SHA-256: $h"
            }
            if {$h ni $want} { lappend want $h }
        }
        set token [incr FetchSerial]
        dict set FetchCalls $token [dict create left 0 fetched {} missing {} command $command]
        # The audience of each hash: the item of ours naming it.
        set where {}
        dict for {key item} [$self Items [$self Own]] {
            foreach b [dict get $item blobs] {
                dict set where [dict get $b hash] [list [dict get $item audience] [dict get $b bytes]]
            }
        }
        set ask {}
        foreach h $want {
            if {[$self HasBytes $h]} { dict with FetchCalls $token { lappend fetched $h }; continue }
            if {![dict exists $where $h] || [lindex [dict get $where $h] 1] > $KEEP_MAX} {
                dict with FetchCalls $token { lappend missing $h }
                continue
            }
            dict with FetchCalls $token { incr left }
            if {[dict exists $Lazy $h]} {
                dict lappend Lazy $h $token
                continue
            }
            dict set Lazy $h [list $token]
            dict lappend ask [lindex [dict get $where $h] 0] $h
        }
        dict for {aud hs} $ask {
            for {set i 0} {$i < [llength $hs]} {incr i $FETCH_BATCH} {
                set batch [lrange $hs $i [expr {$i + $FETCH_BATCH - 1}]]
                # A request the stream refuses to take (one down that
                # throws rather than answers) settles its hashes missing at
                # once; one dropped on its way is answered by the iq
                # layer's own refusal (failAll), the same.
                if {[catch {
                    $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
                        j items -node [DataNode $aud] { foreach h $batch { j item -id $h } }
                    }] -command [mymethod OnFetched $batch]
                } err]} {
                    jlog inform "shared fetch: not asked: $err"
                    foreach h $batch { $self Settle $h 0 }
                }
            }
        }
        $self FetchDone $token
        return
    }

    method OnFetched {batch stanza} {
        set got {}
        if {[xsearch $stanza -get @type] ne "error"} {
            xsearch $stanza pubsub items item -script itemNode {
                set id [xsearch $itemNode -get @id]
                if {$id in $batch && ![dict exists $got $id]} {
                    dict set got $id [xsearch $itemNode data -get body]
                }
            }
        }
        foreach h $batch {
            set ok 0
            set body [dict getdef $got $h ""]
            if {$body ne "" && [string length $body] <= $KEEP_MAX * 4 / 3 + 8
                    && ![catch {binary decode base64 -strict [string map {"\n" "" "\r" "" " " ""} $body]} bytes]} {
                if {[string length $bytes] <= $KEEP_MAX && [Hex $bytes] eq $h} {
                    $self PutBytes $h $bytes
                    $client emit shared <Blob> -jid [$self Own] -hash $h
                    set ok 1
                } else {
                    jlog inform "shared: our bytes under $h dropped: not what their hash names"
                }
            }
            $self Settle $h $ok
        }
    }

    # Hash $h of the fetch calls waiting for it settled, fetched or (ok 0)
    # missing; it is no longer on its way, so a later fetch asks again.
    method Settle {h ok} {
        set tokens [dict getdef $Lazy $h {}]
        dict unset Lazy $h
        foreach token $tokens {
            if {![dict exists $FetchCalls $token]} continue
            dict with FetchCalls $token {
                if {$ok} { lappend fetched $h } else { lappend missing $h }
                incr left -1
            }
            $self FetchDone $token
        }
    }

    # A fetch call answered once nothing of it is on its way.
    method FetchDone {token} {
        if {![dict exists $FetchCalls $token]} return
        set call [dict get $FetchCalls $token]
        if {[dict get $call left] > 0} return
        dict unset FetchCalls $token
        set cmd [dict get $call command]
        if {$cmd ne ""} {
            {*}$cmd [dict create fetched [dict get $call fetched] missing [dict get $call missing]]
        }
    }

    method visible {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        dict set Visible $jid 1
        dict for {key item} [$self Items $jid] { $self FetchBlobs $jid $key $item }
    }

    method invisible {args} {
        dict unset Visible [jid norm [jid bare [dict get $args -jid]]]
    }

    method refresh {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set command [dict getdef $args -command ""]
        $self Refresh $jid $command
        return
    }

    # -- our own -----------------------------------------------------------------

    proc Fields {aud} {
        list pubsub#access_model $aud pubsub#persist_items true pubsub#max_items max
    }

    method Refuse {args} {
        $client RefuseAnonymous {*}$args
    }

    method Failed {onerror code text} {
        if {$onerror ne ""} {
            ::tacky::xmpp::refusal::coded $code {*}$onerror $text
            return
        }
        return -code error -errorcode $code $text
    }

    proc Condition {stanza} { ::xmpp::client::pte_seal::errorCondition $stanza }

    # A refused publish's words: the server's quota of what the account
    # keeps in PEP (<resource-constraint/>) starts with `storage full`,
    # which a host shows as such; any other condition is named.
    proc Refused {cond what} {
        if {$cond eq "resource-constraint"} {
            return "storage full: the server refused $what over the account's quota (resource-constraint)"
        }
        return "the server refused $what: $cond"
    }

    method Unsupported {cond} {
        expr {$cond in {feature-not-implemented not-acceptable unsupported-access-model precondition-not-met}}
    }

    method put_blob {args} {
        $self Refuse "share bytes"
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client shared put_blob $command [dict getdef $args -onerror ""]]
        set aud [Audience [dict getdef $args -audience ""]]
        set data [dict getdef $args -data ""]
        set type [dict getdef $args -type application/octet-stream]
        if {$type eq ""} { set type application/octet-stream }
        if {$type ni $BLOB_TYPES} {
            return -code error -errorcode {TACKY SHARED TYPE} \
                "shared put_blob: -type must be one of [join $BLOB_TYPES {, }]"
        }
        set n [string length $data]
        if {$n == 0} { return -code error -errorcode {TACKY SHARED EMPTY} "shared put_blob: -data is empty" }
        if {$n > $PUBLISH_MAX} {
            return -code error -errorcode {TACKY SHARED TOO_LARGE} \
                "shared put_blob: $n bytes, over the $PUBLISH_MAX a shared item's bytes may have"
        }
        set h [Hex $data]
        set held [$self DataHashes $aud]
        if {$h ni $held} {
            if {[llength $held] >= $DATA_NODE_MAX} {
                return -code error -errorcode {TACKY SHARED NODE_FULL} \
                    "shared put_blob: storage full: the $aud data node holds its item limit of $DATA_NODE_MAX (resource-constraint)"
            }
            # Its place taken now, before anything goes out.
            dict set PutsInFlight $aud $h 1
        }
        set item [j item -id $h { j data -ns $NS_DATA -body [binary encode base64 $data] }]
        if {[catch {
            $self Probe $aud [DataNode $aud] [mymethod PublishProbed [DataNode $aud] $item [Fields $aud] \
                [mymethod OnBlobPublished $aud $h $data $type $command $onerror]]
        } err opts]} {
            $self ReleasePending $aud $h
            return -options $opts $err
        }
        return
    }

    method ReleasePending {aud h} {
        if {[dict exists $PutsInFlight $aud $h]} { dict unset PutsInFlight $aud $h }
    }

    # The distinct items our data node of $aud holds as far as we know:
    # the hashes our own items of that audience name (read from the
    # server at every start, a lazy saved.* item's too, so the count is
    # right after a restart and on another device) and those put here and
    # not named yet (Meta blobs, until a publish or a retraction sweeps
    # them; SweepStale), and those on their way (PutsInFlight). put_blob holds
    # it under DATA_NODE_MAX.
    method DataHashes {aud} {
        set out [dict create]
        dict for {key item} [$self Items [$self Own]] {
            if {[dict get $item audience] ne $aud} continue
            foreach b [dict get $item blobs] { dict set out [dict get $b hash] 1 }
        }
        foreach h [dict getdef [$self Meta blobs] $aud {}] { dict set out $h 1 }
        foreach h [dict keys [dict getdef $PutsInFlight $aud {}]] { dict set out $h 1 }
        dict keys $out
    }

    # The publish once Probe answered: {*}$done $made $stanza.
    method PublishProbed {node item fields done made} {
        $client pubsub publishItem $node $item $fields [linsert $done end $made]
    }

    # {*}$cmd 1 when our node $node of a roster or whitelist audience is not
    # there (the publish that follows makes it), 0 otherwise: only a node
    # made here is given the audience's readers after the publish. The
    # readers are this device's (module state, not synced), so a node there
    # already keeps the ones it has: another device's change of them is not
    # undone (a member removed there added back). A read that fails counts
    # as there: the node then has no readers but us, never more.
    method Probe {aud node cmd} {
        if {$aud ni {roster whitelist}} { {*}$cmd 0; return }
        $client iq request -type get -to [$self Own] \
            -payload [j query -ns http://jabber.org/protocol/disco#info -node $node] \
            -command [list apply {{cmd stanza} {
                {*}$cmd [expr {[xsearch $stanza -get @type] eq "error"
                    && [::xmpp::client::pte_seal::errorCondition $stanza] eq "item-not-found"}]
            }} $cmd]
    }

    method OnBlobPublished {aud h data type command onerror made stanza} {
        $self ReleasePending $aud $h
        if {[xsearch $stanza -get @type] eq "error"} {
            set cond [Condition $stanza]
            set code [expr {[$self Unsupported $cond] ? {TACKY SHARED UNSUPPORTED} : [list TACKY SHARED $cond]}]
            if {$onerror ne ""} { {*}$onerror "shared put_blob: [Refused $cond "the bytes"]" }
            return
        }
        $self PutBytes $h $data
        if {$made} { $self AudienceAfterPublish $aud [DataNode $aud] }
        set types [$self Meta types]
        dict set types $h $type
        $self PutMeta types $types
        set mine [dict getdef [$self Meta blobs] $aud {}]
        if {$h ni $mine} { lappend mine $h }
        set m [$self Meta blobs]
        dict set m $aud $mine
        $self PutMeta blobs $m
        set puts [$self Meta puts]
        dict set puts $h [tacky::clock seconds]
        $self PutMeta puts $puts
        set r [dict create hash $h bytes [string length $data] type $type cached 1]
        if {$command ne ""} { {*}$command $r }
    }

    method publish {args} {
        $self Refuse "share an item"
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client shared publish $command [dict getdef $args -onerror ""]]
        set key [dict getdef $args -key ""]
        if {![ValidKey $key]} {
            return -code error -errorcode {TACKY SHARED BAD_KEY} \
                "shared publish: -key must be \[a-z0-9\]\[a-z0-9._-\], at most 64"
        }
        set value [dict getdef $args -value ""]
        if {![ValidValue $value]} {
            return -code error -errorcode {TACKY SHARED BAD_VALUE} \
                "shared publish: -value must be at most 16384 bytes of text XML 1.0 can carry"
        }
        set type [dict getdef $args -type application/json]
        if {$type eq ""} { set type application/json }
        if {[string length $type] > 128 || [regexp {[\s;]} $type]} {
            return -code error -errorcode {TACKY SHARED BAD_VALUE} "shared publish: -type is no media type"
        }
        set aud [Audience [dict getdef $args -audience ""]]
        set hashes [dict getdef $args -blobs {}]
        if {[llength $hashes] > $MAX_BLOBS} {
            return -code error -errorcode {TACKY SHARED BAD_VALUE} "shared publish: at most $MAX_BLOBS -blobs"
        }
        set blobs {}
        foreach h $hashes {
            set h [string tolower $h]
            if {![ValidHash $h]} {
                return -code error -errorcode {TACKY SHARED BAD_VALUE} "shared publish: -blobs holds no SHA-256: $h"
            }
            set bytes [[$self Store] module_get [$self Acc] $DATA_MODULE $h]
            if {$bytes eq ""} {
                return -code error -errorcode {TACKY SHARED NO_BLOB} \
                    "shared publish: no bytes under $h here; put_blob them to the audience first"
            }
            lappend blobs [dict create hash $h bytes [string length $bytes] type [$self BlobType $h]]
        }
        set ts [tacky::clock microseconds]
        set item [dict create value $value type $type ts $ts audience $aud blobs $blobs]
        set cur [$self Item [$self Own] $key]
        set was [dict getdef $cur audience ""]
        set xml [j item -id $key {
            j shared -ns $BASE -ts $ts -type $type {
                j value -body $value
                foreach b $blobs {
                    j blob -hash [dict get $b hash] -bytes [dict get $b bytes] -type [dict get $b type]
                }
            }
        }]
        $self Probe $aud [Node $aud] [mymethod PublishProbed [Node $aud] $xml [Fields $aud] \
            [mymethod OnPublished $key $item $was $command $onerror]]
        return
    }

    method BlobType {h} {
        dict getdef [$self Meta types] $h application/octet-stream
    }

    # WAS: the audience the key had when this publish went out. The server's
    # event for the new item may come before its answer, and the item held
    # then names the new audience already.
    method OnPublished {key item was command onerror made stanza} {
        set own [$self Own]
        if {[xsearch $stanza -get @type] eq "error"} {
            set cond [Condition $stanza]
            set why [if {[$self Unsupported $cond]} {string cat UNSUPPORTED} else {string cat $cond}]
            if {$onerror ne ""} {
                if {$cond eq "resource-constraint"} {
                    {*}$onerror "shared publish: [Refused $cond "the item"]"
                } else {
                    {*}$onerror "shared publish: the server refused it ($why): $cond"
                }
            }
            return
        }
        set aud [dict get $item audience]
        if {$made} { $self AudienceAfterPublish $aud [Node $aud] }
        # Our item node of $aud holds items now: one found absent later is
        # a server's loss, not a node never used (SweepStale).
        set published [$self Meta published]
        if {![dict exists $published $aud]} { dict set published $aud 1; $self PutMeta published $published }
        set cur [$self Item $own $key]
        $self PutItem $own $key $item
        $self Tell $own $key $item
        if {$cur ne ""} { lappend was [dict get $cur audience] }
        foreach old [lsort -unique $was] {
            if {$old eq $aud} continue
            $client pubsub retract -node [Node $old] -id $key \
                -command [list apply {{r} {}}] -onerror [mymethod OnStaleFailed $key]
        }
        $self Sweep
        if {$command ne ""} { {*}$command [$self View $own $key $item] }
    }

    method OnStaleFailed {key msg} {
        $client emit shared <Failed> -op retract_old -key $key -condition $msg
    }

    # Our bytes no item of ours names in their audience are retracted.
    method Sweep {} {
        set own [$self Own]
        set named {}
        dict for {key item} [$self Items $own] {
            foreach b [dict get $item blobs] { dict set named [list [dict get $item audience] [dict get $b hash]] 1 }
        }
        set m [$self Meta blobs]
        set dropped {}
        dict for {aud hashes} $m {
            set keep {}
            foreach h $hashes {
                if {[dict exists $named [list $aud $h]]} { lappend keep $h; continue }
                lappend dropped $h
                $client pubsub retract -node [DataNode $aud] -id $h -command [list apply {{r} {}}] \
                    -onerror [mymethod BlobRetractFailed $h]
            }
            dict set m $aud $keep
        }
        if {[llength $dropped]} {
            $self PutMeta blobs $m
            $self ReleaseBytes $dropped
        }
    }

    method BlobRetractFailed {h msg} {
        $client emit shared <Failed> -op retract_blob -key $h -condition $msg
    }

    method retract {args} {
        $self Refuse "take a shared item away"
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client shared retract $command [dict getdef $args -onerror ""]]
        set key [dict getdef $args -key ""]
        if {![ValidKey $key]} {
            return -code error -errorcode {TACKY SHARED BAD_KEY} "shared retract: -key is no key"
        }
        set own [$self Own]
        set cur [$self Item $own $key]
        set aud [if {$cur eq ""} {string cat presence} else {dict get $cur audience}]
        set node [Node $aud]
        $client iq request -type set -to $own -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
            j retract -node $node -notify true { j item -id $key }
        }] -command [mymethod OnRetractAnswer $key $cur $node $command $onerror]
        return
    }

    # Already gone from the server counts as done. The condition is read
    # from the stanza: a server's <text/> (ejabberd writes one) is no
    # condition.
    method OnRetractAnswer {key cur node command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "result"
                || [dict get [stanza_error $stanza] condition] eq "item-not-found"} {
            $self OnRetracted $key $cur $command ""
            return
        }
        if {$onerror ne ""} {
            {*}$onerror "Could not retract $key from $node: [stanza_error_text $stanza]"
        }
    }

    method OnRetracted {key cur command args} {
        set own [$self Own]
        $self PutItem $own $key ""
        if {$cur ne ""} {
            $self ReleaseBytes [lmap b [dict get $cur blobs] {dict get $b hash}]
            $self Tell $own $key ""
        }
        $self Sweep
        if {$command ne ""} { {*}$command "" }
    }

    # Who reads an audience, by the server's word of both its nodes (source
    # `server`). Where the server cannot be asked, does not say, or has
    # neither node yet: this device's own choice (source `device`), which
    # another device may have changed.
    method audience {args} {
        set aud [dict getdef $args -audience ""]
        if {$aud ni {roster whitelist}} {
            return -code error -errorcode {TACKY SHARED BAD_AUDIENCE} "shared audience: -audience is roster or whitelist"
        }
        set command [dict getdef $args -command ""]
        if {[catch {$client conn state} st] || $st ne "connected"} {
            if {$command ne ""} { {*}$command [$self Chosen $aud device] }
            return
        }
        set token [incr ::tacky_shared::Serial]
        set ::tacky_shared::Pending($token) [dict create left 2 there 0 fail 0 said {}]
        foreach node [list [Node $aud] [DataNode $aud]] {
            $self ReadAudience $aud $node [mymethod OnAudienceSaid $token $aud $command]
        }
        return
    }

    method OnAudienceSaid {token aud command state said} {
        upvar #0 ::tacky_shared::Pending($token) p
        switch -- $state {
            there {
                dict set p there 1
                if {$aud eq "whitelist"} {
                    set said [lmap {j aff} $said {
                        if {$aff ni $READERS || [$self IsOwn $j]} continue
                        if {[catch {jid norm $j} who]} { set who $j }
                        string cat $who
                    }]
                }
                dict lappend p said {*}$said
            }
            refused { dict set p fail 1 }
        }
        if {[dict incr p left -1; dict get $p left] > 0} return
        set done $p
        unset p
        if {$command eq ""} return
        if {[dict get $done fail] || ![dict get $done there]} {
            {*}$command [$self Chosen $aud device]
            return
        }
        {*}$command [dict merge [dict create audience $aud groups {} members {} source server] \
            [dict create [Readers $aud] [lsort -unique [dict get $done said]]]]
    }

    # The field of an audience that names its readers.
    proc Readers {aud} { if {$aud eq "roster"} { string cat groups } else { string cat members } }

    # This device's own choice, as a SharedAudience.
    method Chosen {aud source} {
        set a [dict getdef [$self Meta audiences] $aud {}]
        dict create audience $aud groups [dict getdef $a groups {}] members [dict getdef $a members {}] source $source
    }

    method IsOwn {j} {
        expr {![catch {jid matches-bare $j [$self Own]} own] && $own}
    }

    # The server's word on who reads our $node, as {*}$done STATE SAID:
    # there (SAID the affiliations, {jid affiliation ...}, or the roster
    # groups), absent (no such node) or refused (SAID the condition).
    method ReadAudience {aud node done} {
        set what [expr {$aud eq "roster" ? "configure" : "affiliations"}]
        $client iq request -type get -to [$self Own] \
            -payload [j pubsub -ns $NS_OWNER { j $what -node $node }] \
            -command [mymethod OnAudienceRead $what $done]
    }

    method OnAudienceRead {what done stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set cond [Condition $stanza]
            {*}$done [expr {$cond eq "item-not-found" ? "absent" : "refused"}] $cond
            return
        }
        set n [lindex [xsearch $stanza pubsub $what] 0]
        if {$what eq "configure" && $n ne ""} { set n [lindex [xsearch $n x -ns jabber:x:data] 0] }
        if {$n eq ""} { {*}$done refused undefined-condition; return }
        set said {}
        if {$what eq "configure"} {
            foreach f [dict get [::tacky::forms::parse $n] fields] {
                if {[dict get $f var] eq "pubsub#roster_groups_allowed"} { set said [dict get $f value] }
            }
        } else {
            foreach a [xsearch $n affiliation] {
                lappend said [xsearch $a -get @jid] [xsearch $a -get @affiliation]
            }
        }
        {*}$done there $said
    }

    # Answers once both nodes, the items' and the bytes', took the readers;
    # an error when either's could not be read or changed. A node not there
    # yet is no error: the publish that makes it gives it this choice
    # (OnPublished, OnBlobPublished); a later publish never does.
    method set_audience {args} {
        $self Refuse "choose an audience"
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client shared set_audience $command [dict getdef $args -onerror ""]]
        set aud [dict getdef $args -audience ""]
        if {$aud ni {roster whitelist}} {
            return -code error -errorcode {TACKY SHARED BAD_AUDIENCE} "shared set_audience: -audience is roster or whitelist"
        }
        set m [$self Meta audiences]
        set before [dict getdef $m $aud {}]
        set a $before
        if {$aud eq "roster"} {
            dict set a groups [lsort -unique [dict getdef $args -groups {}]]
        } else {
            set members {}
            foreach j [dict getdef $args -members {}] {
                if {![jid valid $j]} { error "shared set_audience: not a JID: \"$j\"" }
                # We own the node: a member's place would be less.
                if {![$self IsOwn $j]} { lappend members [jid norm [jid bare $j]] }
            }
            dict set a members [lsort -unique $members]
        }
        dict set m $aud $a
        $self PutMeta audiences $m
        set token [incr ::tacky_shared::Serial]
        set ::tacky_shared::Pending($token) [dict create left 2 there 0 fail ""]
        set done [mymethod OnAudiencePart $token $aud $a $command $onerror]
        foreach node [list [Node $aud] [DataNode $aud]] {
            $self ReadAudience $aud $node [mymethod OnReadersRead $aud $node $a \
                [dict getdef $before members {}] $done]
        }
        return
    }

    # The server said who reads $node: everyone but us who may and is not
    # chosen loses it, whichever device or client let them in. BEFORE, this
    # device's last choice, goes too: a call still on its way may be adding
    # them after the server spoke. The chosen are all written, for the same
    # reason, but one who owns the node or publishes to it reads already.
    method OnReadersRead {aud node a before done state said} {
        if {$state eq "absent"} { {*}$done 0 ""; return }
        if {$state eq "refused"} { {*}$done 1 $said; return }
        if {$aud eq "roster"} { $self WriteReaders $aud $node $a {*}$done; return }
        set chosen [lmap j [dict get $a members] { jid compared $j }]
        set affs {}
        set above {}
        foreach j $before { dict set affs $j none }
        foreach {j aff} $said {
            if {$aff ni $READERS || [$self IsOwn $j]} continue
            if {[catch {jid compared $j} who]} { set who $j }
            if {$who ni $chosen} {
                dict set affs $j none
            } elseif {$aff ne "member"} {
                lappend above $who
            }
        }
        foreach j [dict get $a members] {
            if {[jid compared $j] in $above} { dict unset affs $j } else { dict set affs $j member }
        }
        $self WriteReaders $aud $node [dict create affs $affs] {*}$done
    }

    # The readers written to $node: a roster's `groups`, a whitelist's
    # `affs`. {*}$args THERE COND: COND "" when the server took them.
    method WriteReaders {aud node what args} {
        set ok [list apply {{done r} { {*}$done 1 "" }} $args]
        set ko [list apply {{done msg} {
            set cond [dict getdef [::tacky::xmpp::refusal::current] condition $msg]
            # Gone since: nobody reads it.
            if {$cond eq "item-not-found"} { {*}$done 0 "" } else { {*}$done 1 $cond }
        }} $args]
        if {$aud eq "roster"} {
            $client pubsub set_configuration -jid [$self Own] -node $node \
                -values [list pubsub#access_model roster pubsub#roster_groups_allowed [dict getdef $what groups {}]] \
                -command $ok -onerror $ko
            return
        }
        set affs [dict get $what affs]
        if {![dict size $affs]} { {*}$args 1 ""; return }
        # Raises on an address the server lists that is none: not taken away.
        if {[catch {
            $client pubsub set_affiliations -jid [$self Own] -node $node -affiliations $affs -command $ok -onerror $ko
        } err]} { {*}$args 1 $err }
    }

    method OnAudiencePart {token aud a command onerror there cond} {
        upvar #0 ::tacky_shared::Pending($token) p
        if {$there} { dict set p there 1 }
        if {$cond ne "" && [dict get $p fail] eq ""} { dict set p fail $cond }
        if {[dict incr p left -1; dict get $p left] > 0} return
        set done $p
        unset p
        set fail [dict get $done fail]
        if {$fail ne ""} {
            set code [list TACKY SHARED $fail]
            set why "the server did not change who reads: $fail"
            if {[$self Unsupported $fail]} {
                set code {TACKY SHARED UNSUPPORTED}
                set why "UNSUPPORTED: $why"
            }
            $self Failed $onerror $code "shared set_audience: $why"
            return
        }
        if {$command ne ""} {
            {*}$command [dict merge [dict create audience $aud groups {} members {} \
                source [expr {[dict get $done there] ? "server" : "device"}]] $a]
        }
    }

    # After a publish that made a roster or whitelist node: its readers set
    # on it (a node the publish made has none yet; Probe).
    method AudienceAfterPublish {aud node} {
        if {$aud ni {roster whitelist}} return
        set a [dict getdef [$self Meta audiences] $aud {}]
        set affs {}
        foreach j [dict getdef $a members {}] { if {![$self IsOwn $j]} { dict set affs $j member } }
        $self WriteReaders $aud $node [dict merge $a [dict create affs $affs]] \
            {*}[mymethod AudienceApplied $node]
    }

    method AudienceApplied {node there cond} {
        if {$cond ne ""} { $client emit shared <Failed> -op audience -key $node -condition $cond }
    }
}

namespace eval ::tacky_shared {
    variable Serial 0
    variable Pending
    array set Pending {}
}
