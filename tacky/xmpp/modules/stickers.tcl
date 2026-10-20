# tacky_stickers - XEP-0449 Stickers (0.2.0): the account's sticker packs,
# kept in its store and on its own PEP node, and a sticker sent as a message.
#
# tacky stickers packs -acc $acc                 -> list of StickerPack
#     The packs the account holds, in the order they came.
# tacky stickers import_pack -acc $acc -uri $uri -> the pack's id
#     $uri is the XEP's pubsub item URI,
#     xmpp:JID?pubsub;action=retrieve;node=NODE;item=ID (the item fetched
#     from that JID's node), or an https: URL whose document is the <pack/>
#     (or an <item/> holding one); plain http only to this machine, as for
#     every transfer. The pack is kept under the hash its publisher
#     declares; the item id must be that hash's first 24 characters, and a
#     pack with no <hash/> is refused. Our own computation (PackHash) is
#     checked beside it and only warns when it differs.
#     It is kept, published to the account's own node under the same item
#     id unless it carries <restricted/>, and <PacksChanged> goes out.
#     Answered once kept; the publish follows.
# tacky stickers add -acc $acc -url $url ?-name $text? ?-pack_id $id?
#                                                -> the sticker's id
#     One image at an https: URL, fetched (at most MaxStickerBytes), its
#     sha-256 taken and its media type and size in pixels read off its
#     first bytes (PNG, WebP, GIF, JPEG; AVIF by type alone), added as an
#     item to the pack $pack_id names, or to the account's "My stickers"
#     (made when there is none). -name is the sticker's text, its <desc/>
#     (the fallback body a sticker goes out with), by default the file's
#     name without its extension. A pack that changes has a new hash and so
#     a new id: the new item is published and the old one retracted, and
#     <PacksChanged> goes out. The same file already in the pack changes
#     nothing and answers its id.
# tacky stickers remove_pack -acc $acc -id $id
#     Forget a pack and retract it from the account's own node; answered
#     once the server has (its refusal is the error; the pack is gone here
#     all the same).
# tacky stickers send -acc $acc -jid $chat -pack_id $id -sticker_id $sid
#                                                -> the row's timestamp
#     `message send` with the sticker: the body is its name, and beside it
#     the <sticker pack=.../> and a XEP-0447 <file-sharing/> built from the
#     pack's item (message.tcl StickerNodes), content that rides inside the
#     OMEMO envelope in an encrypted chat; stored, retried and confirmed as
#     every send is.
#
# tacky listen stickers <PacksChanged>   ;# -acc $acc
#
# The account's own node. On every fresh <Ready> the node's items are read
# and every pack the store lacks is taken (another device's import); while
# online, the node's events do the same (pubsub.tcl -own-only), a
# retraction forgets its pack, and a purge or deletion of the node forgets
# every pack that was on it (a restricted one, never published, stays).
# The disco features are urn:xmpp:stickers:0 and its +notify. A pack is
# published with publish-options persist_items, max_items max and
# access_model open (the XEP's SHOULD: others may fetch what we share), and
# a node that refuses them (precondition-not-met) takes the item with the
# configuration it has.
#
# Receiving a sticker is the message module's: a <sticker/> beside a
# <file-sharing/> marks the row `sticker` 1 with the pack it names
# (message.tcl ParseSticker), the share its attachment as for any file.

snit::type tacky_stickers {
    typevariable NS urn:xmpp:stickers:0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable NS_PUBSUB_ERRORS http://jabber.org/protocol/pubsub#errors
    typevariable NS_META urn:xmpp:file:metadata:0
    typevariable NS_SFS urn:xmpp:sfs:0
    typevariable NS_HASHES urn:xmpp:hashes:2
    typevariable NS_URLDATA http://jabber.org/protocol/url-data
    typevariable XML_LANG {http://www.w3.org/XML/1998/namespace lang}
    # The XEP-0300 functions a pack may be hashed with (tacky::crypto).
    typevariable Algos {sha-256 sha-512 sha3-256 sha3-512}
    typevariable OwnPackName "My stickers"
    # Bounds on what is taken from a peer or a URL.
    typevariable MaxPackBytes 1048576
    typevariable MaxStickerBytes 4194304
    typevariable MaxStickers 512
    typevariable FetchTimeoutMs 30000
    typevariable PublishOptions {pubsub#persist_items true pubsub#max_items max
                                 pubsub#access_model open}

    variable client
    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NS -own-only [mymethod OnNotification]
        $client caps addFeature $NS
        $client caps addFeature $NS+notify
        $client bus subscribe $self <Ready> [mymethod OnReady]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler $NS}
    }

    # -- the host's calls ----------------------------------------------------

    tackymethod packs {args} {
        set db [$self Db]
        set acc [$client account_id]
        set out {}
        foreach {id hash name summary restricted} [$db eval {
                SELECT id, hash, name, summary, restricted FROM sticker_pack
                WHERE account_id = $acc ORDER BY position}] {
            set stickers {}
            foreach {sid shash mime sname size width height urls suggest} [$db eval {
                    SELECT id, hash, mime, name, size, width, height, urls, suggest
                    FROM sticker WHERE account_id = $acc AND pack_id = $id ORDER BY position}] {
                lappend stickers [dict create id $sid hash $shash mime $mime name $sname \
                    size $size width $width height $height \
                    url [lindex $urls 0] suggest $suggest]
            }
            lappend out [dict create id $id hash $hash name $name summary $summary \
                restricted $restricted stickers $stickers]
        }
        return $out
    }

    method import_pack {args} {
        set uri [string trim [dict get $args -uri]]
        set command [dict getdef $args -command ""]
        set onerror [dict getdef $args -onerror ""]
        if {[regexp -nocase {^xmpp:} $uri]} {
            if {[catch {::tacky::XmppUri $uri} parsed]} {
                error "stickers import_pack: $parsed"
            }
            set from [dict get $parsed jid]
            set params [dict get $parsed params]
            set node [dict getdef $params node ""]
            set item [dict getdef $params item ""]
            if {[dict get $parsed action] ne "pubsub" || ![jid valid $from]
                    || $node eq "" || $item eq ""} {
                error "stickers import_pack: not a pubsub item URI (xmpp:JID?pubsub;action=retrieve;node=...;item=...): $uri"
            }
            $client iq request -type get -to $from \
                -payload [j pubsub -ns $NS_PUBSUB {
                    j items -node $node { j item -id $item }
                }] \
                -command [mymethod OnItemFetched $from $node $item $command $onerror]
            return
        }
        if {[regexp -nocase {^https?://} $uri]} {
            $self Fetch $uri "" $MaxPackBytes [mymethod OnDocumentFetched $uri $command $onerror]
            return
        }
        error "stickers import_pack: give an xmpp: pubsub item URI or an https: URL, not \"$uri\""
    }

    method OnItemFetched {from node itemId command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            Fail $onerror "Could not fetch the sticker pack $itemId from $from: [stanza_error_text $stanza]"
            return
        }
        set item [lindex [xsearch $stanza pubsub items item @id $itemId] 0]
        set pack [expr {$item eq "" ? "" : [lindex [xsearch $item pack -ns $NS] 0]}]
        if {$pack eq ""} {
            Fail $onerror "$from has no sticker pack $itemId on $node"
            return
        }
        $self Import $pack $itemId $command $onerror
    }

    method OnDocumentFetched {uri command onerror result} {
        if {[dict get $result status] ne "ok" || [dict get $result code] < 200
                || [dict get $result code] > 299} {
            Fail $onerror "Could not fetch the sticker pack at $uri: [FetchError $result]"
            return
        }
        if {[catch {::tacky::core::xml::parse [string trim [dict get $result body]]} doc]} {
            Fail $onerror "The document at $uri is not XML: $doc"
            return
        }
        set itemId ""
        set pack ""
        if {[dict get $doc tag] eq "pack" && [dict get $doc ns] eq $NS} {
            set pack $doc
        } elseif {[dict get $doc tag] eq "item"} {
            set itemId [xsearch $doc -get @id]
            set pack [lindex [xsearch $doc pack -ns $NS] 0]
        }
        if {$pack eq ""} {
            Fail $onerror "The document at $uri holds no <pack xmlns='$NS'/>"
            return
        }
        $self Import $pack $itemId $command $onerror
    }

    # Verify, keep, publish (unless restricted) and announce a pack fetched
    # for an import; $itemId is the id it was served under ("" for none).
    method Import {pack itemId command onerror} {
        if {[catch {ParsePack $pack} info]} {
            Fail $onerror "The sticker pack cannot be read: $info"
            return
        }
        set id [dict get $info id]
        if {$itemId ne "" && $itemId ne $id} {
            Fail $onerror "The sticker pack is served as item $itemId, but its <hash/> makes its id $id"
            return
        }
        # A pack only declares its id: one that names a pack held already
        # replaces it only when it is the same pack, or when tacky's own
        # hash agrees with what it declares.
        if {[$self Has $id] && ![dict get $info verified]
                && [$self PackXml $id] ne [dict get $info xml]} {
            Fail $onerror "The sticker pack declares the id $id of a different pack held here; not imported"
            return
        }
        if {[catch {$self Keep $info} err]} {
            Fail $onerror "The sticker pack cannot be kept: $err"
            return
        }
        if {![dict get $info restricted]} {
            $self Publish $id $pack
        }
        $client emit stickers <PacksChanged>
        Answer $command $id
    }

    method remove_pack {args} {
        set id [dict get $args -id]
        set command [dict getdef $args -command ""]
        set onerror [dict getdef $args -onerror ""]
        if {![$self Has $id]} {
            error "stickers remove_pack: no sticker pack \"$id\""
        }
        $self Forget $id
        $client emit stickers <PacksChanged>
        $self Retract $id [list apply {{command onerror id stanza} {
            if {[xsearch $stanza -get @type] eq "error"} {
                set why [stanza_error_text $stanza]
                if {[dict get [stanza_error $stanza] condition] ne "item-not-found"} {
                    ::tacky_stickers::Fail $onerror "Could not retract the sticker pack $id: $why"
                    return
                }
            }
            ::tacky_stickers::Answer $command ""
        }} $command $onerror $id]
    }

    method add {args} {
        set url [string trim [dict get $args -url]]
        set command [dict getdef $args -command ""]
        set onerror [dict getdef $args -onerror ""]
        if {![regexp -nocase {^https?://[^/?#]+} $url]} {
            error "stickers add: -url must be an https: URL (plain http only to this machine), not \"$url\""
        }
        # The image's bytes land in a file: a memory answer is text (UTF-8,
        # tacky::http Complete) and would not be the image. A backend that
        # writes no file (the browser worker's `memory`, `none`) cannot add.
        set backend [[$client cget -owner] transfer cget -backend]
        if {$backend ni {builtin host}} {
            error "stickers add: the transfer backend `$backend` writes no files; the image cannot be fetched here"
        }
        set packId [dict getdef $args -pack_id ""]
        if {$packId ne ""} {
            if {![$self Has $packId]} {
                error "stickers add: no sticker pack \"$packId\""
            }
            if {[$self Restricted $packId]} {
                error "stickers add: the sticker pack \"$packId\" is restricted"
            }
        }
        set name [string trim [dict getdef $args -name ""]]
        set tmp [file tempfile path tackysticker-]
        close $tmp
        $self Fetch $url $path $MaxStickerBytes \
            [mymethod OnStickerFetched $url $path $name $packId $command $onerror]
    }

    method OnStickerFetched {url path name packId command onerror result} {
        try {
            if {[dict get $result status] ne "ok" || [dict get $result code] < 200
                    || [dict get $result code] > 299} {
                Fail $onerror "Could not fetch the sticker at $url: [FetchError $result]"
                return
            }
            set f [open $path rb]
            set bytes [read $f]
            close $f
        } finally {
            file delete -force $path
        }
        if {[string length $bytes] == 0} {
            Fail $onerror "The sticker at $url is empty"
            return
        }
        lassign [ImageInfo $bytes] mime width height
        if {$mime eq ""} {
            Fail $onerror "The file at $url is not an image a sticker can be (PNG, WebP, GIF, JPEG or AVIF)"
            return
        }
        if {$name eq ""} {
            set name [file rootname [attachment_display_name $url]]
            if {$name eq ""} { set name sticker }
        }
        set hash [binary encode base64 [::tacky::crypto::digest sha-256 $bytes]]
        # The pack it goes to: the one named, else ours by its name.
        if {$packId eq ""} {
            set packId [$self OwnPackId]
        }
        if {$packId ne "" && ![$self Has $packId]} {
            Fail $onerror "The sticker pack $packId went while the sticker was fetched"
            return
        }
        if {$packId ne ""} {
            set old [::tacky::core::xml::parse [$self PackXml $packId]]
            foreach item [xsearch $old item -ns $NS] {
                foreach pair [hash_nodes [lindex [xsearch $item file -ns $NS_META] 0]] {
                    if {$pair eq [list sha-256 $hash]} {
                        Answer $command $hash
                        return
                    }
                }
            }
        } else {
            set old [j pack -ns $NS { j name -ns $::tacky_stickers::NS -body $::tacky_stickers::OwnPackName }]
        }
        set item [j item -ns $NS {
            j file -ns $::tacky_stickers::NS_META {
                j media-type -body $mime
                j desc -body $name
                j size -body [string length $bytes]
                if {$width > 0 && $height > 0} { j dimensions -body ${width}x$height }
                j hash -ns $::tacky_stickers::NS_HASHES -algo sha-256 -body $hash
            }
            j sources -ns $::tacky_stickers::NS_SFS {
                j url-data -ns $::tacky_stickers::NS_URLDATA -target $url
            }
        }]
        if {[llength [xsearch $old item -ns $NS]] >= $MaxStickers} {
            Fail $onerror "The sticker pack is full ($MaxStickers stickers)"
            return
        }
        # Written and read back, so every element names its namespace as
        # one off the wire does.
        set pack [::tacky::core::xml::parse [::tacky::core::xml::write [WithItem $old $item]]]
        set info [ParsePack $pack]
        set newId [dict get $info id]
        if {$packId ne ""} {
            $self Replace $packId $info
        } else {
            $self Keep $info
        }
        # The old item goes only once the new one is on the node, so a
        # refused publish leaves the node with the pack it had.
        set then ""
        if {$packId ne "" && $packId ne $newId} {
            set then [mymethod RetractOld $packId]
        }
        $self Publish $newId $pack "" $then
        $client emit stickers <PacksChanged>
        Answer $command $hash
    }

    tackymethod send {args} {
        set chat [dict get $args -jid]
        set packId [dict get $args -pack_id]
        set stickerId [dict get $args -sticker_id]
        set db [$self Db]
        set acc [$client account_id]
        if {![$self Has $packId]} {
            error "stickers send: no sticker pack \"$packId\""
        }
        set row [$db eval {SELECT hash, mime, name, size, width, height, urls FROM sticker
                           WHERE account_id = $acc AND pack_id = $packId AND id = $stickerId
                           ORDER BY position LIMIT 1}]
        if {[llength $row] == 0} {
            error "stickers send: the pack \"$packId\" has no sticker \"$stickerId\""
        }
        lassign $row hash mime name size width height urls
        set url [lindex $urls 0]
        if {$url eq ""} {
            error "stickers send: the sticker \"$stickerId\" has no source to send"
        }
        # Every hash the pack's item states, as it states them.
        set item [$self ItemOf $packId $stickerId]
        set hashes [hash_nodes [lindex [xsearch $item file -ns $NS_META] 0]]
        set att [dict merge [attachment_dict $url] [dict create type image mime $mime \
            size $size width $width height $height desc $name hashes $hashes]]
        $client message send -acc [dict get $args -acc] -chat $chat -body $name \
            -sticker [dict create pack $packId attachment $att]
    }

    # -- the account's own node ----------------------------------------------

    method OnReady {args} {
        $client iq request -type get \
            -payload [j pubsub -ns $NS_PUBSUB { j items -node $::tacky_stickers::NS }] \
            -command [mymethod OnOwnItems]
    }

    # The node is the account's list: its packs this store lacks are
    # taken, and every unrestricted pack held here that the node no longer
    # has is forgotten (another device removed it, or `add` moved it to a
    # new id while this one was offline). An error (no node yet, no PEP)
    # leaves the store as it is.
    method OnOwnItems {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} return
        set changed 0
        set onNode {}
        foreach item [xsearch $stanza pubsub items item] {
            lappend onNode [xsearch $item -get @id]
            incr changed [$self TakeOwn $item]
        }
        set db [$self Db]
        set acc [$client account_id]
        foreach id [$db eval {SELECT id FROM sticker_pack WHERE account_id = $acc AND restricted = 0}] {
            if {$id ni $onNode} {
                $self Forget $id
                set changed 1
            }
        }
        if {$changed} { $client emit stickers <PacksChanged> }
    }

    # One item of our own node: kept when it verifies and is new here.
    # Answers 1 when it was kept.
    method TakeOwn {item} {
        set itemId [xsearch $item -get @id]
        set pack [lindex [xsearch $item pack -ns $NS] 0]
        if {$pack eq "" || [$self Has $itemId]} { return 0 }
        if {[catch {ParsePack $pack} info] || [dict get $info id] ne $itemId} {
            jlog warn "stickers: the pack $itemId on our own node has no <hash/> or one that does not make that id; not taken"
            return 0
        }
        if {[catch {$self Keep $info} err]} {
            jlog warn "stickers: the pack $itemId on our own node cannot be kept: $err"
            return 0
        }
        return 1
    }

    method OnNotification {stanza} {
        set event [lindex [xsearch $stanza event] 0]
        set changed 0
        if {[llength [xsearch $event purge]] || [llength [xsearch $event delete]]} {
            set db [$self Db]
            set acc [$client account_id]
            foreach id [$db eval {SELECT id FROM sticker_pack
                                  WHERE account_id = $acc AND restricted = 0}] {
                $self Forget $id
                set changed 1
            }
        }
        foreach r [xsearch $event items retract] {
            set id [xsearch $r -get @id]
            if {$id ne "" && [$self Has $id]} {
                $self Forget $id
                set changed 1
            }
        }
        foreach item [xsearch $event items item] {
            incr changed [$self TakeOwn $item]
        }
        if {$changed} { $client emit stickers <PacksChanged> }
    }

    # Publish a pack as item $id of our node; $then runs once the server
    # has taken it.
    method Publish {id pack {fields ""} {then ""}} {
        if {$fields eq ""} { set fields $PublishOptions }
        if {$fields eq "none"} { set fields {} }
        set item [j item -id $id { j #as-is $pack }]
        $client pubsub publishItem $NS $item $fields \
            [mymethod OnPublished $id $pack [expr {[llength $fields] > 0}] $then]
    }

    method OnPublished {id pack withOptions then stanza} {
        if {[xsearch $stanza -get @type] ne "error"} {
            if {$then ne ""} { {*}$then }
            return
        }
        if {$withOptions && [llength [xsearch $stanza error precondition-not-met -ns $NS_PUBSUB_ERRORS]]} {
            $self Publish $id $pack none $then
            return
        }
        jlog warn "stickers: could not publish the pack $id: [stanza_error_text $stanza]"
    }

    method RetractOld {id} {
        $self Retract $id [list apply {{id stanza} {
            if {[xsearch $stanza -get @type] eq "error"} {
                jlog warn "stickers: could not retract the old pack $id: [stanza_error_text $stanza]"
            }
        }} $id]
    }

    method Retract {id command} {
        $client iq request -type set -command $command \
            -payload [j pubsub -ns $NS_PUBSUB {
                j retract -node $::tacky_stickers::NS -notify true { j item -id $id }
            }]
    }

    # -- the store -------------------------------------------------------------

    method Db {} { [$client store] db }

    method Has {id} {
        set acc [$client account_id]
        [$self Db] exists {SELECT 1 FROM sticker_pack WHERE account_id = $acc AND id = $id}
    }

    method Restricted {id} {
        set acc [$client account_id]
        expr {[[$self Db] onecolumn {SELECT restricted FROM sticker_pack
                                    WHERE account_id = $acc AND id = $id}] == 1}
    }

    method PackXml {id} {
        set acc [$client account_id]
        [$self Db] onecolumn {SELECT xml FROM sticker_pack WHERE account_id = $acc AND id = $id}
    }

    # The <item/> of pack $packId whose sticker is $stickerId, "" for none.
    method ItemOf {packId stickerId} {
        set pack [::tacky::core::xml::parse [$self PackXml $packId]]
        foreach item [xsearch $pack item -ns $NS] {
            if {![catch {ParseItem $item} st] && [dict get $st id] eq $stickerId} {
                return $item
            }
        }
        return ""
    }

    # The account's own pack add() fills: the first one named OwnPackName
    # that is not restricted, "" for none.
    method OwnPackId {} {
        set acc [$client account_id]
        set name $OwnPackName
        [$self Db] onecolumn {SELECT id FROM sticker_pack WHERE account_id = $acc
                              AND name = $name AND restricted = 0 ORDER BY position LIMIT 1}
    }

    # Keep a verified pack (ParsePack) at the end of the list, or in its
    # place when it is here already.
    method Keep {info} {
        set db [$self Db]
        set acc [$client account_id]
        set id [dict get $info id]
        $db transaction {
            set pos [$db onecolumn {SELECT position FROM sticker_pack
                                    WHERE account_id = $acc AND id = $id}]
            if {$pos eq ""} {
                set pos [$db onecolumn {SELECT coalesce(max(position), 0) + 1 FROM sticker_pack
                                        WHERE account_id = $acc}]
            }
            $self Write $id $pos $info
        }
    }

    # Put a changed pack (a new id) in the place of pack $oldId.
    method Replace {oldId info} {
        set db [$self Db]
        set acc [$client account_id]
        $db transaction {
            set pos [$db onecolumn {SELECT position FROM sticker_pack
                                    WHERE account_id = $acc AND id = $oldId}]
            $db eval {DELETE FROM sticker WHERE account_id = $acc AND pack_id = $oldId}
            $db eval {DELETE FROM sticker_pack WHERE account_id = $acc AND id = $oldId}
            $self Write [dict get $info id] $pos $info
        }
    }

    method Write {id pos info} {
        set db [$self Db]
        set acc [$client account_id]
        # Every column here is TEXT or INTEGER, in a STRICT table, and a
        # value that is a Tcl byte array (what `binary encode` answers) is
        # bound as a BLOB: each goes in as text.
        set id [AsText $id]
        dict for {k v} $info {
            if {$k ne "stickers"} { dict set info $k [AsText $v] }
        }
        dict set info stickers [lmap st [dict get $info stickers] {
            dict map {k v} $st { AsText $v }
        }]
        dict with info {
            $db eval {DELETE FROM sticker WHERE account_id = $acc AND pack_id = $id}
            $db eval {INSERT OR REPLACE INTO sticker_pack
                          (account_id, id, hash, name, summary, restricted, position, xml)
                      VALUES ($acc, $id, $hash, $name, $summary, $restricted, $pos, $xml)}
            set n 0
            foreach st $stickers {
                incr n
                set sid [dict get $st id]
                set shash [dict get $st hash]
                set mime [dict get $st mime]
                set sname [dict get $st name]
                set size [dict get $st size]
                set width [dict get $st width]
                set height [dict get $st height]
                set urls [dict get $st urls]
                set suggest [dict get $st suggest]
                $db eval {INSERT INTO sticker (account_id, pack_id, position, id, hash, mime,
                              name, size, width, height, urls, suggest)
                          VALUES ($acc, $id, $n, $sid, $shash, $mime, $sname, $size, $width,
                              $height, $urls, $suggest)}
            }
        }
    }

    method Forget {id} {
        set db [$self Db]
        set acc [$client account_id]
        $db transaction {
            $db eval {DELETE FROM sticker WHERE account_id = $acc AND pack_id = $id}
            $db eval {DELETE FROM sticker_pack WHERE account_id = $acc AND id = $id}
        }
    }

    # -- fetching ------------------------------------------------------------

    # One GET through the backend's transfer object, for this account (its
    # certificates and its route): into $path, or into memory when $path is
    # "". $command hears the transfer's result dict.
    method Fetch {url path maxBytes command} {
        set file [expr {$path eq "" ? {} : [list -file $path]}]
        [$client cget -owner] transfer request -method GET -url $url {*}$file \
            -max-bytes $maxBytes -timeout $FetchTimeoutMs \
            -acc [jid bare [$client cget -jid]] \
            -command [list apply {{command token result} { {*}$command $result }} $command]
    }

    proc AsText {v} { encoding convertfrom utf-8 [encoding convertto utf-8 $v] }

    proc FetchError {result} {
        if {[dict get $result status] eq "ok"} { return "HTTP [dict get $result code]" }
        set why [dict getdef $result error ""]
        if {$why eq ""} { set why [dict getdef $result message ""] }
        return $why
    }

    proc Answer {command value} {
        if {$command ne ""} { {*}$command $value }
    }

    proc Fail {onerror msg} {
        if {$onerror ne ""} {
            {*}$onerror $msg
        } else {
            jlog warn "stickers: $msg"
        }
    }

    # -- the pack ------------------------------------------------------------

    # A <pack/> read: {id hash verified name summary restricted xml
    # stickers}. Its identity is what its publisher declares: `hash` its own
    # <hash/> as given and `id` that hash's first 24 characters, which the
    # caller holds the item id to. Our PackHash of it is computed beside it
    # and never decides: `verified` 1 when it agrees, else 0 with one
    # warning naming the pack (a function we do not compute counts as not
    # agreeing), since a reading of §4.3.2 that differs from ours must not
    # cost the user a pack. `stickers` is each item's ParseItem, in order.
    # Errors, saying why, only on a pack with no <hash/> (or one that is no
    # base64 of at least 24 characters), with no items or too many, and on
    # an item ParseItem refuses.
    proc ParsePack {pack} {
        set claim ""
        set algo ""
        foreach h [xsearch $pack hash -ns $NS_HASHES] {
            set claim [string trim [dict get $h body]]
            set algo [string tolower [xsearch $h -get @algo]]
            break
        }
        if {$claim eq ""} { error "it has no <hash/>" }
        if {[string length $claim] < 24 || [catch {binary decode base64 -strict $claim} want]} {
            error "its <hash/> is not base64: $claim"
        }
        set items [xsearch $pack item -ns $NS]
        if {[llength $items] == 0} { error "it has no stickers" }
        if {[llength $items] > $MaxStickers} { error "it has more than $MaxStickers stickers" }
        set stickers [lmap item $items { ParseItem $item }]
        set id [string range $claim 0 23]
        set name [Text $pack name]
        if {$algo ni $Algos} {
            set verified 0
            jlog warn "stickers: pack $id ($name) is hashed with \"$algo\", which tacky does not compute; kept under its declared hash unchecked"
        } else {
            set made [binary encode base64 [PackHash $pack $algo]]
            set verified [expr {$made eq [binary encode base64 $want]}]
            if {!$verified} {
                jlog warn "stickers: pack $id ($name) declares hash $claim, tacky computes $made; kept under its declared hash"
            }
        }
        dict create id $id hash $claim verified $verified \
            name $name summary [Text $pack summary] \
            restricted [expr {[llength [xsearch $pack restricted -ns $NS]] > 0}] \
            xml [::tacky::core::xml::write $pack] stickers $stickers
    }

    # One <item/> of a pack: {id hash mime name size width height urls
    # suggest}. Its <file/> must carry a <desc/> with no xml:lang (its name)
    # and a hash; its id is the base64 of its sha-256, or of its first hash
    # when it has none, `hash` that hash as algo:base64, `urls` the https
    # sources of its <sources/>.
    proc ParseItem {item} {
        set file [lindex [xsearch $item file -ns $NS_META] 0]
        if {$file eq ""} { error "a sticker has no <file/>" }
        set desc [Desc $file]
        if {$desc eq ""} { error "a sticker has no <desc/>" }
        set hashes [hash_nodes $file]
        if {[llength $hashes] == 0} { error "the sticker \"$desc\" has no hash" }
        set pick [lindex $hashes 0]
        foreach pair $hashes {
            if {[lindex $pair 0] eq "sha-256"} { set pick $pair; break }
        }
        set size [string trim [xsearch $file size -get body]]
        if {![string is entier -strict $size] || $size < 0 || $size >= 2**53} { set size 0 }
        set att [MergeFileMetadata {width 0 height 0} $file]
        set urls {}
        foreach target [xsearch $item sources -ns $NS_SFS url-data -gather @target] {
            if {[StickerUrl $target]} { lappend urls $target }
        }
        dict create id [lindex $pick 1] hash [join $pick :] \
            mime [string trim [xsearch $file media-type -get body]] name $desc \
            size $size width [dict get $att width] height [dict get $att height] \
            urls $urls suggest [xsearch $item suggest -gather body]
    }

    # Whether a pack's source is one a sticker may be sent with in a
    # cleartext <url-data/>: https, or plain http to this machine (what the
    # transfer allows). Never an aesgcm:// URL, whose fragment is its key.
    proc StickerUrl {url} {
        if {[regexp -nocase {^https://[^/?#\s]+} $url]} { return 1 }
        regexp -nocase {^http://(127(\.[0-9]+){3}|localhost|\[::1\])(:[0-9]+)?(/|$)} $url
    }

    # The <desc/> of a <file/> that carries no xml:lang.
    proc Desc {file} {
        foreach d [xsearch $file desc] {
            if {[Lang $d] eq ""} { return [dict get $d body] }
        }
        return ""
    }

    # A pack's <name/> or <summary/> to show: the one with no xml:lang, else
    # the first.
    proc Text {pack tag} {
        set all [xsearch $pack $tag -ns $NS]
        foreach n $all {
            if {[Lang $n] eq ""} { return [dict get $n body] }
        }
        if {[llength $all]} { return [dict get [lindex $all 0] body] }
        return ""
    }

    proc Lang {node} {
        set attrs [dict get $node attrs]
        if {[dict exists $attrs $XML_LANG]} { return [dict get $attrs $XML_LANG] }
        return [dict getdef $attrs xml:lang ""]
    }

    # XEP-0449 §4.3.2, to the letter: the raw digest under $algo of
    #   Meta     each <name/> and <summary/> as its element name, its
    #            xml:lang and its text, each followed by 0x1f, the whole
    #            followed by 0x1e; these sorted bytewise and joined, then
    #            0x1c;
    #   Stickers each <item/> as its <file/>'s <desc/> text and 0x1e, then
    #            its <file/>'s <hash/>es, each its algo and its text each
    #            followed by 0x1f, the whole followed by 0x1e, sorted
    #            bytewise and joined, then 0x1d; these sorted bytewise and
    #            joined, then 0x1c;
    # Meta then Stickers, every text UTF-8. Text is taken as it stands, not
    # trimmed.
    proc PackHash {pack algo} {
        set U \x1f; set R \x1e; set G \x1d; set F \x1c
        set meta {}
        foreach child [dict get $pack children] {
            set tag [dict get $child tag]
            if {$tag ni {name summary} || [dict get $child ns] ne $NS} continue
            lappend meta [encoding convertto utf-8 \
                "$tag$U[Lang $child]$U[dict get $child body]$U$R"]
        }
        set stickers {}
        foreach item [xsearch $pack item -ns $NS] {
            set file [lindex [xsearch $item file -ns $NS_META] 0]
            set hs {}
            foreach h [xsearch $file hash -ns $NS_HASHES] {
                lappend hs [encoding convertto utf-8 \
                    "[xsearch $h -get @algo]$U[dict get $h body]$U$R"]
            }
            lappend stickers [string cat [encoding convertto utf-8 "[Desc $file]$R"] \
                [join [lsort $hs] ""] $G]
        }
        set bytes [string cat [join [lsort $meta] ""] $F [join [lsort $stickers] ""] $F]
        return [::tacky::crypto::digest $algo $bytes]
    }

    # $pack with $item appended after its last <item/>, and its <hash/> made
    # anew (sha-256) at its end.
    proc WithItem {pack item} {
        set kids {}
        set last -1
        foreach child [dict get $pack children] {
            if {[dict get $child tag] eq "hash" && [dict get $child ns] eq $NS_HASHES} continue
            lappend kids $child
            if {[dict get $child tag] eq "item"} { set last [expr {[llength $kids] - 1}] }
        }
        if {$last < 0} {
            lappend kids $item
        } else {
            set kids [linsert $kids [expr {$last + 1}] $item]
        }
        dict set pack children $kids
        set h [binary encode base64 [PackHash $pack sha-256]]
        dict lappend pack children [j hash -ns $NS_HASHES -algo sha-256 -body $h]
        return $pack
    }

    # {mime width height} of an image read off its first bytes, the size 0
    # 0 where it is not cheap to read; {} for none we take.
    proc ImageInfo {bytes} {
        set w 0; set h 0
        if {[string range $bytes 0 7] eq "\x89PNG\r\n\x1a\n"} {
            if {[string range $bytes 12 15] eq "IHDR"} {
                binary scan $bytes @16IuIu w h
            }
            return [list image/png $w $h]
        }
        if {[string range $bytes 0 3] eq "RIFF" && [string range $bytes 8 11] eq "WEBP"} {
            switch -- [string range $bytes 12 15] {
                "VP8 " {
                    if {[binary scan $bytes @26susu w h] == 2} {
                        set w [expr {$w & 0x3fff}]; set h [expr {$h & 0x3fff}]
                    }
                }
                VP8L {
                    if {[binary scan $bytes @21iu b] == 1} {
                        set w [expr {($b & 0x3fff) + 1}]
                        set h [expr {(($b >> 14) & 0x3fff) + 1}]
                    }
                }
                VP8X {
                    if {[binary scan $bytes @24cucucucucucu a b c d e f] == 6} {
                        set w [expr {1 + ($a | ($b << 8) | ($c << 16))}]
                        set h [expr {1 + ($d | ($e << 8) | ($f << 16))}]
                    }
                }
            }
            return [list image/webp $w $h]
        }
        if {[string range $bytes 0 5] in {GIF87a GIF89a}} {
            binary scan $bytes @6susu w h
            return [list image/gif $w $h]
        }
        if {[string range $bytes 0 1] eq "\xff\xd8"} {
            # The first start-of-frame marker (C0..CF, not C4 C8 CC).
            set at 2
            set n [string length $bytes]
            while {$at + 8 < $n} {
                binary scan $bytes @${at}cucuSu ff marker len
                if {$ff != 0xff} break
                if {$marker in {0xd8 0x01} || ($marker >= 0xd0 && $marker <= 0xd7)} {
                    incr at 2
                    continue
                }
                if {$marker >= 0xc0 && $marker <= 0xcf && $marker ni {0xc4 0xc8 0xcc}} {
                    binary scan $bytes @[expr {$at + 5}]SuSu h w
                    break
                }
                incr at [expr {2 + $len}]
            }
            return [list image/jpeg $w $h]
        }
        if {[string range $bytes 4 7] eq "ftyp" && [string range $bytes 8 11] in {avif avis}} {
            return [list image/avif 0 0]
        }
        return {}
    }
}
