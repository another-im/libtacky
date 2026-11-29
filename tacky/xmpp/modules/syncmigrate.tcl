# tacky_syncmigrate - the one-time move of the account's older feature
# nodes into the sync store and shared items (docs/protocol/sync-0.md
# section 7), and their deletion once the new data is on the server.
#
# Per account, once a session's store read settled (sync whenReady), unless
# the store holds `tacky`/`migrated`:
#
#   1. Read each old node, under its 1.3 name and its 1.2 urn:tacky: name
#      (a 1.2 item opens under urn:tacky:sealed:1, pte_seal openLegacy), and
#      take this device's own copies the older modules kept in its settings
#      (drafts, pins, chat styles, the publish flag, the installation's
#      tags list, our profile style and cover with their bytes).
#   2. Write the well-known `shared` entries under the old stamps (section
#      7.2) and publish the shared items (profile-style, cover).
#   3. Once the store is quiet, read it back (sync verify) and our shared
#      items (shared refresh): every entry there at its stamp or newer, each
#      item present.
#   4. Only then delete each old node all of whose items opened here (or
#      that holds none); a node with an item this device could not open is
#      left for a device that can. The 1.2 names of the lists libtacky keeps
#      on their 1.3 nodes (mute, chatpins, ...) are deleted once that 1.3
#      node holds an item.
#   5. When nothing was left, `tacky`/`migrated` {"v":1}, and <Migrated>.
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

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client bus subscribe $self sync:<Synced> [mymethod OnSynced]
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

    method OnSynced {args} {
        if {!$::tacky_syncmigrate::ENABLED} return
        if {$Run ne "" || [$self Done]} return
        if {![catch {$client anonymous} anon] && $anon} return
        if {[$client sync status] eq "" || [dict get [$client sync status] state] ne "ready"} return
        $self start
    }

    # -- 1. reading ----------------------------------------------------------

    method start {} {
        set serial [incr Serial]
        set Run [dict create serial $serial pending 0 nodes {} items {} profile {} entries {} \
            moved 0 deleted {} left {} unmoved {}]
        # Every old node of the account, by name: {status present|absent|error
        # unopened N items {...}}
        dict for {name pair} $MOVED {
            foreach node $pair {
                if {$node ne ""} { $self Fetch $serial $node }
            }
        }
        dict for {key pair} $PROFILE_NODES { foreach node $pair { $self Fetch $serial $node } }
        # A kept list's 1.3 node is read only when its 1.2 node is there
        # (OnFetched): an account that never had one asks nothing of it.
        dict for {old new} $KEPT { $self Fetch $serial $old }
        foreach node $DEAD { $self Fetch $serial $node }
    }

    method Fetch {serial node} {
        dict incr Run pending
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

    # Every item of a moved node opened: {ts text id} each; the node's
    # count of items that did not open is kept (they keep it from deletion).
    method Opened {node} {
        set rec [dict getdef [dict get $Run nodes] $node {}]
        set out {}
        set failed 0
        foreach it [dict getdef $rec items {}] {
            if {[catch {$self OpenItem $node $it} r]} {
                incr failed
                continue
            }
            lassign $r ts text
            lappend out [list $ts $text [xsearch $it -get @id]]
        }
        dict set Run nodes $node failed $failed
        return $out
    }

    # -- 2. writing ----------------------------------------------------------

    method Gathered {serial} {
        set entries {}
        foreach {k v} [$self Drafts] { lappend entries $k $v }
        foreach {k v} [$self Pins] { lappend entries $k $v }
        foreach {k v} [$self Styles] { lappend entries $k $v }
        foreach {k v} [$self Tags] { lappend entries $k $v }
        # {key {value ts}} -> the store.
        set check {}
        dict for {key vt} $entries {
            lassign $vt value ts
            if {[catch {$client sync put shared $key $value $ts} r]} {
                # Not in the store: the nodes it came from stay, its key told.
                jlog inform "sync migrate: $key not moved: $r"
                dict lappend Run unmoved $key
                foreach node [dict get $MOVED [KeyGroup $key]] {
                    if {$node ne ""} { $self ItemFailed $node }
                }
                continue
            }
            lappend check shared $key $ts
            dict incr Run moved
        }
        dict set Run check $check
        # Then the shared items, one after the other.
        dict set Run profile [$self ProfileItems]
        $self NextShared $serial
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

    # An item of $node that opened but was not taken (it did not parse, or
    # what it gave did not go into the store): the node is not deleted.
    method ItemFailed {node} {
        set rec [dict getdef [dict get $Run nodes] $node {}]
        dict set Run nodes $node [dict replace $rec failed [expr {[dict getdef $rec failed 0] + 1}]]
    }

    # Drafts: the newest of this device's own and each node's per chat; a
    # clear newer than all of them leaves none.
    method Drafts {} {
        set best {}
        foreach key [$client setting list] {
            if {[string match "draft:*" $key]} {
                set val [$client setting get -key $key]
                if {[llength $val] == 2 && [string is entier -strict [lindex $val 0]]} {
                    Better best [string range $key 6 end] [lindex $val 0] [lindex $val 1]
                }
            }
        }
        foreach node [dict get $MOVED drafts] {
            foreach r [$self Opened $node] {
                lassign $r ts text chat
                if {[catch {::tacky::core::xml::parse $text} n] || [dict get $n tag] ne "draft"} {
                    $self ItemFailed $node
                    continue
                }
                Better best $chat $ts [xsearch $n body -get body]
            }
        }
        set out {}
        dict for {chat d} $best {
            lassign $d ts text
            if {$text eq "" || ![$self Movable $chat]} continue
            set cleared [$client setting get -key draft_cleared:$chat]
            if {[string is entier -strict $cleared] && $cleared >= $ts} continue
            dict set out draft/$chat [list [Json obj text [Json str $text]] $ts]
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
    # one entry per chat under its stamp.
    method Pins {} {
        set ts [$client setting get -key chatsync_pins_ts]
        if {![string is entier -strict $ts]} { set ts 0 }
        set pins [$client setting get -key chatsync_pins]
        if {[catch {dict size $pins}]} { set pins {} }
        foreach node [dict get $MOVED pins] {
            foreach r [$self Opened $node] {
                lassign $r rts text
                if {[catch {ParsePins $text} rp]} {
                    $self ItemFailed $node
                    continue
                }
                if {$rts <= $ts} continue
                set ts $rts
                set pins $rp
            }
        }
        if {$ts <= 0} { set ts 1 }
        set out {}
        dict for {chat list} $pins {
            if {![$self Movable $chat] || ![llength $list]} continue
            set items [lmap p $list {
                Json obj id [Json str [dict get $p id]] at [dict getdef $p at 0] \
                    also [Json arr [lmap a [dict getdef $p also {}] {Json str $a}]]
            }]
            dict set out pins/$chat [list [Json arr $items] $ts]
        }
        return $out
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

    # Chat styles: the newest whole list; the publish flag on its own stamp.
    method Styles {} {
        set ts [$client setting get -key chatsync_styles_ts]
        if {![string is entier -strict $ts]} { set ts 0 }
        set styles [$client setting get -key chatsync_styles]
        if {[catch {dict size $styles}]} { set styles {} }
        foreach node [dict get $MOVED chatstyle] {
            foreach r [$self Opened $node] {
                lassign $r rts text
                if {[catch {ParseStyles $text} rs]} {
                    $self ItemFailed $node
                    continue
                }
                if {$rts <= $ts} continue
                set ts $rts
                set styles $rs
            }
        }
        set out {}
        if {$ts > 0} {
            dict for {chat style} $styles {
                set key [expr {$chat eq "" ? "chatstyle" : "chatstyle/$chat"}]
                if {$chat ne "" && ![$self Movable $chat]} continue
                dict set out $key [list [StyleJson $style] $ts]
            }
        }
        set pts [$client setting get -key chatsync_style_publish_ts]
        set on [$client setting get -key chatsync_style_publish]
        if {![string is entier -strict $pts]} { set pts 0 }
        foreach r [$self Opened https://ns.another.im/style-publish/0] {
            lassign $r rts text
            if {[catch {::tacky::core::xml::parse $text} n] || [set v [xsearch $n -get @on]] ni {0 1}} {
                $self ItemFailed https://ns.another.im/style-publish/0
                continue
            }
            if {$rts <= $pts} continue
            set pts $rts
            set on $v
        }
        if {$pts > 0 && $on in {0 1}} {
            dict set out style-publish [list [Json obj on [expr {$on ? "true" : "false"}]] $pts]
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
        foreach node [dict get $MOVED tags] {
            foreach r [$self Opened $node] {
                lassign $r ts text
                if {[catch {$backend tags applyRemote $ts $text ""}]} { $self ItemFailed $node }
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
            $self WaitQuiet $serial [expr {[tacky::clock milliseconds] + $::tacky_syncmigrate::QUIET_LIMIT_MS}]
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
        if {!$ok} {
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
        $self Delete $serial $notOk
    }

    # -- 4. deleting ---------------------------------------------------------

    # $notOk: the shared items' keys whose old nodes stay.
    method Delete {serial notOk} {
        set nodes [dict get $Run nodes]
        set del {}
        set left {}
        dict for {name pair} $MOVED {
            foreach node $pair {
                if {$node eq ""} continue
                set rec [dict getdef $nodes $node {}]
                switch -- [dict getdef $rec status absent] {
                    absent { continue }
                    error { lappend left $node; continue }
                }
                if {[dict getdef $rec failed 0] > 0} { lappend left $node } else { lappend del $node }
            }
        }
        dict for {key pair} $PROFILE_NODES {
            foreach node $pair {
                if {[dict getdef [dict getdef $nodes $node {}] status absent] ne "present"} continue
                if {$key ni $notOk} { lappend del $node } else { lappend left $node }
            }
        }
        dict for {old new} $KEPT {
            if {[dict getdef [dict getdef $nodes $old {}] status absent] ne "present"} continue
            set n [dict getdef $nodes $new {}]
            if {[dict getdef $n status absent] eq "present" && [llength [dict get $n items]]} {
                lappend del $old
            } else {
                lappend left $old
            }
        }
        foreach node $DEAD {
            if {[dict getdef [dict getdef $nodes $node {}] status absent] eq "present"} { lappend del $node }
        }
        dict set Run left $left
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
        if {$ok} { dict lappend Run deleted $node } else { dict lappend Run left $node }
        dict incr Run todo -1
        if {[dict get $Run todo] == 0} { $self Finish $serial }
    }

    method Finish {serial} {
        set r $Run
        set Run ""
        if {![llength [dict get $r left]]} {
            catch {$client sync put tacky migrated {{"v":1}} [tacky::clock microseconds] [$client sync Dev]}
        }
        set unmoved [lsort -unique [dict getdef $r unmoved {}]]
        $client emit sync <Migrated> -moved [dict get $r moved] -deleted [dict get $r deleted] \
            -left [dict get $r left] -unmoved $unmoved
        jlog inform "sync migrate: [dict get $r moved] moved, [llength [dict get $r deleted]] old node(s) deleted,\
            [llength [dict get $r left]] left"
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
    # this session.
    variable QUIET_LIMIT_MS 60000
    # 0 keeps the move from running (a suite of the store alone).
    variable ENABLED 1
}
