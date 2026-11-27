package require sha1

if 0 {
    tacky_cover - the profile cover: a wide background picture a person
    shows behind their avatar and name (https://ns.another.im/cover/0,
    docs/protocol/cover-0.md). No XEP has one, so it is published the way
    XEP-0084 publishes an avatar: the image in a data node, a metadata node
    naming it, both PEP, contacts told by +notify.

    Ours and everyone else's are kept like avatars: metadata per JID
    (module state cover_meta), the bytes per SHA-1 (cover_data), shared by
    every JID naming them. A contact's new hash is fetched while the host
    marks the JID visible (a profile page open), else parked until it does;
    the account's own cover is always fetched (the host shows it in its
    navigation's head). The bytes are stored and sent as given: cropping,
    scaling and encoding are the host's.

    Tacky API:
        tacky cover metadata -acc $acc -jid $jid
            {hash type bytes width height}, or {} when none is cached
        tacky cover data -acc $acc -hash $hash
            The image bytes stored under a hash ("" when none)
        tacky cover publish -acc $acc -data $bytes ?-type $mime? ?-width $w? ?-height $h? ?-command $cb? ?-onerror $ecb?
            Publish our cover: data item, then metadata. At most 72 KiB.
        tacky cover disable -acc $acc ?-command $cb? ?-onerror $ecb?
            Publish an empty metadata item and drop our local copy
        tacky cover refresh -acc $acc -jid $jid ?-command $cb? ?-onerror $ecb?
            Read a JID's metadata node again
        tacky cover visible -acc $acc -jid $jid
            The host shows the JID's cover: fetch it, re-emit <Update>
        tacky cover invisible -acc $acc -jid $jid
            Drop the mark

    Events:
        tacky listen cover <Update> -acc ...
            Payload: -jid <bare-jid> -hash <sha1> (-hash "" when removed)
}

tacky::type tacky_cover {

    typevariable DATA_NODE https://ns.another.im/cover/0#data
    typevariable META_NODE https://ns.another.im/cover/0#metadata

    # The largest cover we publish: 72 KiB, as an avatar, keeping the data
    # item's stanza (base64, a third larger) under 100 KiB (modern XMPP,
    # User Profiles). A larger one is refused before the wire.
    typevariable PublishMaxBytes 73728
    # The largest cover kept for anyone else; past it the metadata is
    # dropped and nothing is fetched.
    typevariable MaxBytes 1048576

    variable client
    variable VisibleJids {}
    # JID -> hash announced while the JID was not shown: fetched on its
    # next `visible`.
    variable Parked {}
    # {jid hash} -> 1 for a data fetch on its way.
    variable DataAsked {}

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # A stranger's metadata is not taken (pubsub.tcl, -contacts).
        $client pubsub handler $META_NODE -contacts [mymethod OnNotification]
        $client caps addFeature $META_NODE+notify
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self <Ready> [mymethod OnReady]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler $META_NODE}
    }

    # The marks survive: they are what the host shows, not the session's.
    method OnDisconnect {args} {
        set Parked {}
        set DataAsked {}
    }

    # A visible JID (our own included) whose row names bytes nothing holds
    # -- a fetch cut by the disconnect -- is asked again.
    method OnReady {args} {
        set jids [dict keys $VisibleJids]
        lappend jids [$self Own]
        foreach jid [lsort -unique $jids] {
            set meta [$self Meta $jid]
            if {$meta eq ""} continue
            set hash [dict get $meta hash]
            if {![$self HasBytes $hash]} { $self FetchData $jid $hash }
        }
    }

    method Own {} {
        jid norm [jid bare [$client cget -jid]]
    }

    # ---- what the host asks ----

    tackymethod metadata {args} {
        set jid [jid norm [jid noquery [dict get $args -jid]]]
        set meta [$self Meta $jid]
        if {$meta eq ""} { return {} }
        dict with meta {}
        list hash $hash type $type bytes $bytes width $width height $height
    }

    tackymethod data {args} {
        [$client store] module_get [$client account_id] cover_data [dict get $args -hash]
    }

    method visible {args} {
        set jid [jid norm [jid noquery [dict get $args -jid]]]
        dict set VisibleJids $jid 1
        if {[dict exists $Parked $jid]} {
            set hash [dict get $Parked $jid]
            dict unset Parked $jid
            $self FetchData $jid $hash
            return
        }
        set meta [$self Meta $jid]
        if {$meta eq ""} return
        set hash [dict get $meta hash]
        if {[$self HasBytes $hash]} {
            $client emit cover <Update> -jid $jid -hash $hash
        } else {
            $self FetchData $jid $hash
        }
    }

    method invisible {args} {
        dict unset VisibleJids [jid norm [jid noquery [dict get $args -jid]]]
    }

    method IsVisible {jid} {
        expr {[dict exists $VisibleJids $jid] || $jid eq [$self Own]}
    }

    # The image types taken for a picture, lower-case, parameters refused:
    # PNG, JPEG, WebP and GIF, which every host draws as an image. Anything
    # else (image/svg+xml, which can carry script) is "".
    proc ImageType {v} {
        set v [string tolower [string trim $v]]
        expr {$v in {image/png image/jpeg image/webp image/gif} ? $v : ""}
    }

    # ---- our own cover ----

    method publish {args} {
        $client RefuseAnonymous "publish a cover"
        set opts [dict merge {-type image/jpeg -width "" -height "" -command "" -onerror ""} $args]
        set command [dict get $opts -command]
        set onerror [tacky_onerror $client cover publish $command [dict get $opts -onerror]]
        set data [dict getdef $opts -data ""]
        set given [dict get $opts -type]
        set bytes [string length $data]
        if {$data eq ""} {
            return -code error -errorcode {TACKY COVER EMPTY} "cover publish: -data is required"
        }
        set mime [ImageType $given]
        if {$mime eq ""} {
            return -code error -errorcode {TACKY COVER TYPE} \
                "cover publish: -type must be image/png, image/jpeg, image/webp or image/gif, not \"$given\""
        }
        if {$bytes > $PublishMaxBytes} {
            jlog warn "cover publish: a $mime of $bytes bytes refused, over the $PublishMaxBytes-byte cap"
            return -code error -errorcode {TACKY COVER TOO_LARGE} \
                "cover publish: the image is $bytes bytes, over the\
                [expr {$PublishMaxBytes / 1024}] KiB a cover may have; scale or compress it first"
        }
        foreach k {-width -height} {
            set v [dict get $opts $k]
            if {$v ne "" && ![regexp {^[0-9]{1,9}$} $v]} {
                error "cover publish: $k must be a size in pixels, not \"$v\""
            }
        }
        set r [dict create data $data type $mime bytes $bytes \
            hash [::sha1::sha1 -hex $data] \
            width [dict get $opts -width] height [dict get $opts -height]]
        # The data first, the metadata once the server holds it: a reader
        # told of the metadata asks for bytes that must be there.
        $client pubsub publishItem $DATA_NODE [j item -id [dict get $r hash] {
            j data -ns $::tacky_cover::DATA_NODE \
                -body [binary encode base64 -maxlen 0 [dict get $r data]]
        }] [$self AccessFields] [mymethod OnDataPublished $r $command $onerror]
        return
    }

    # The access model the profile's visibility gives the picture nodes
    # (vcard set_visibility), none until one is chosen.
    method AccessFields {} {
        if {[catch {$client vcard PictureFields} f]} { return {} }
        return $f
    }

    proc InfoAttrs {r} {
        set attrs [list -id [dict get $r hash] -bytes [dict get $r bytes] -type [dict get $r type]]
        foreach k {width height} {
            if {[dict get $r $k] ne ""} { lappend attrs -$k [dict get $r $k] }
        }
        return $attrs
    }

    method OnDataPublished {r command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            Answer $onerror [ErrorText $stanza "Cover data publish failed"]
            return
        }
        $client pubsub publishItem $META_NODE [j item -id [dict get $r hash] {
            j metadata -ns $::tacky_cover::META_NODE {
                j info {*}[::tacky_cover::InfoAttrs $r]
            }
        }] [$self AccessFields] [mymethod OnMetaPublished $r $command $onerror]
    }

    method OnMetaPublished {r command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            Answer $onerror [ErrorText $stanza "Cover publish failed"]
            return
        }
        # Ours at once, not on the server's echo.
        set own [$self Own]
        set hash [dict get $r hash]
        $self Cache $own $hash [dict get $r data] [dict get $r type] \
            [dict get $r bytes] [dict get $r width] [dict get $r height]
        $client emit cover <Update> -jid $own -hash $hash
        Answer $command ""
    }

    method disable {args} {
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client cover disable $command [dict getdef $args -onerror ""]]
        $client pubsub publishItem $META_NODE [j item {
            j metadata -ns $::tacky_cover::META_NODE
        }] [$self AccessFields] [mymethod OnDisabled $command $onerror]
        return
    }

    method OnDisabled {command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            Answer $onerror [ErrorText $stanza "Cover removal failed"]
            return
        }
        $self Forget [$self Own]
        Answer $command ""
    }

    proc Answer {callback message} {
        if {$callback ne ""} { {*}$callback $message }
    }

    proc ErrorText {stanza fallback} {
        set err [stanza_error $stanza]
        set text [dict get $err text]
        if {$text eq ""} { set text [dict get $err condition] }
        if {$text eq ""} { return $fallback }
        return "$fallback: $text"
    }

    # ---- everyone's covers ----

    method refresh {args} {
        set jid [jid norm [jid noquery [dict get $args -jid]]]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client cover refresh $command [dict getdef $args -onerror ""]]
        $client iq request -to $jid -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $::tacky_cover::META_NODE -max_items 1
            }] -command [mymethod OnRefreshResult $jid $command $onerror]
        return
    }

    # item-not-found: no node, so no cover. Any other refusal changes
    # nothing and is the caller's error.
    method OnRefreshResult {jid command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            set err [stanza_error $stanza]
            if {[dict get $err condition] eq "item-not-found"} {
                $self Forget $jid
                Answer $command ""
                return
            }
            Answer $onerror [ErrorText $stanza "Could not read the cover of $jid"]
            return
        }
        set meta [lindex [xsearch $stanza pubsub items item metadata -ns $META_NODE] 0]
        if {$meta eq ""} {
            # An empty node: no cover.
            $self Forget $jid
        } else {
            $self TakeMetadata $jid $meta
        }
        Answer $command ""
    }

    # A notification of the metadata node (pubsub.tcl has judged the
    # sender: our own account or a contact, from the bare JID).
    method OnNotification {stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        if {[llength [xsearch $stanza event delete]] || [llength [xsearch $stanza event purge]]} {
            $self Forget $from
            return
        }
        set gone [lmap id [xsearch $stanza event items retract -gather @id] { string tolower $id }]
        set meta [lindex [xsearch $stanza event items item metadata -ns $META_NODE] 0]
        if {$meta eq ""} {
            set cur [$self Meta $from]
            if {$cur ne "" && [dict get $cur hash] in $gone} { $self Forget $from }
            return
        }
        $self TakeMetadata $from $meta
    }

    # A <metadata/>: empty says no cover; else its first <info/> naming an
    # item of the data node by a SHA-1, within the size cap, is the cover.
    method TakeMetadata {jid meta} {
        set infos [xsearch $meta info]
        if {![llength $infos]} {
            $self Forget $jid
            return
        }
        set picked ""
        foreach info $infos {
            lassign [xsearch $info -get {@id @type @bytes @width @height @url}] \
                hash mime bytes width height url
            set hash [string tolower $hash]
            if {$url ne "" || ![regexp {^[0-9a-f]{40}$} $hash]} continue
            foreach v {bytes width height} {
                if {![regexp {^[0-9]{1,9}$} [set $v]]} { set $v "" }
            }
            if {$bytes ne "" && $bytes > $MaxBytes} continue
            set mime [ImageType $mime]
            set picked [list $hash $mime $bytes $width $height]
            break
        }
        if {$picked eq ""} {
            jlog inform "cover: no usable <info/> in $jid's metadata"
            return
        }
        lassign $picked hash mime bytes width height
        $self PutMeta $jid $hash $mime $bytes $width $height
        if {[$self HasBytes $hash]} {
            dict unset Parked $jid
            $client emit cover <Update> -jid $jid -hash $hash
        } elseif {[$self IsVisible $jid]} {
            $self FetchData $jid $hash
        } else {
            dict set Parked $jid $hash
        }
    }

    method FetchData {jid hash} {
        if {[dict exists $DataAsked [list $jid $hash]]} return
        dict set DataAsked [list $jid $hash] 1
        $client iq request -to $jid -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $::tacky_cover::DATA_NODE { j item -id $hash }
            }] -command [mymethod OnDataResult $jid $hash]
    }

    method OnDataResult {jid hash stanza} {
        dict unset DataAsked [list $jid $hash]
        if {[xsearch $stanza -get @type] eq "error"} return
        set b64 [xsearch $stanza pubsub items item data -ns $DATA_NODE -get body]
        if {$b64 eq ""} return
        set b64 [string map {\n "" \r "" " " "" \t ""} $b64]
        if {[string length $b64] > ($MaxBytes + 2) / 3 * 4} {
            jlog error "Dropping $jid's cover: over the $MaxBytes byte cap"
            return
        }
        if {[catch {binary decode base64 -strict $b64} data] || $data eq ""} {
            jlog error "Dropping $jid's cover: not base64"
            return
        }
        # Stored under the hash, shared by every JID naming it: bytes that
        # are not that image are nobody's.
        if {[::sha1::sha1 -hex $data] ne $hash} {
            jlog error "Dropping $jid's cover: not the image $hash"
            return
        }
        # The metadata may have moved on while this was asked.
        set meta [$self Meta $jid]
        if {$meta eq "" || [dict get $meta hash] ne $hash} return
        [$client store] commit [list \
            [::tacky::core::storage::op_module_put [$client account_id] cover_data $hash $data]]
        $client emit cover <Update> -jid $jid -hash $hash
    }

    # ---- the cache ----

    method Meta {jid} {
        [$client store] module_get_text [$client account_id] cover_meta $jid
    }

    method HasBytes {hash} {
        expr {[[$client store] module_get [$client account_id] cover_data $hash] ne ""}
    }

    method MetaOp {jid hash mime bytes width height} {
        ::tacky::core::storage::op_module_put_text [$client account_id] cover_meta $jid \
            [dict create hash $hash type $mime bytes $bytes width $width height $height]
    }

    method PutMeta {jid hash mime bytes width height} {
        set old [$self Meta $jid]
        [$client store] commit [list [$self MetaOp $jid $hash $mime $bytes $width $height]]
        if {$old ne ""} { $self Release [dict get $old hash] $hash }
    }

    method Cache {jid hash data mime bytes width height} {
        set old [$self Meta $jid]
        [$client store] commit [list \
            [::tacky::core::storage::op_module_put [$client account_id] cover_data $hash $data] \
            [$self MetaOp $jid $hash $mime $bytes $width $height]]
        if {$old ne ""} { $self Release [dict get $old hash] $hash }
    }

    # A JID's cover gone: its row dropped, the bytes unless another JID
    # names them, and the host told -- when there was one.
    method Forget {jid} {
        dict unset Parked $jid
        set old [$self Meta $jid]
        if {$old eq ""} return
        [$client store] commit [list \
            [::tacky::core::storage::op_module_delete [$client account_id] cover_meta $jid]]
        $self Release [dict get $old hash]
        $client emit cover <Update> -jid $jid -hash ""
    }

    method Release {old {new ""}} {
        if {$old eq "" || $old eq $new} return
        foreach {key value} [[$client store] module_prefix [$client account_id] cover_meta] {
            set meta [encoding convertfrom utf-8 $value]
            if {[dict exists $meta hash] && [dict get $meta hash] eq $old} return
        }
        [$client store] commit [list \
            [::tacky::core::storage::op_module_delete [$client account_id] cover_data $old]]
    }
}
