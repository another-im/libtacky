package require sha1

if 0 {
    tacky_cover - the profile cover: a wide background picture a person
    shows behind their avatar and name (https://ns.another.im/cover/0,
    docs/protocol/cover-0.md). No XEP has one, so it is published the way
    XEP-0084 publishes an avatar: the image in a data node, a metadata node
    naming it, both PEP, contacts told by +notify.

    Ours and everyone else's are kept like avatars: metadata per JID
    (module state cover_meta), the bytes per SHA-1 (cover_data), shared by
    every JID naming them (the marks and the bytes in pepblob.tcl's
    tacky_pep_blob, which profilestyle.tcl shares). A contact's new hash is fetched while the host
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
    # The marks, the parked hashes and the bytes (pepblob.tcl).
    component blob

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # A stranger's metadata is not taken (pubsub.tcl, -contacts).
        $client pubsub handler $META_NODE -contacts [mymethod OnNotification]
        $client caps addFeature $META_NODE+notify
        install blob using tacky_pep_blob ${selfns}::blob -client $client \
            -data-node $DATA_NODE -data-module cover_data -meta-module cover_meta \
            -max-bytes $MaxBytes -label cover -hash-of [myproc HashOf] \
            -updated [mymethod Updated]
    }

    destructor {
        catch {$client pubsub unhandler $META_NODE}
    }

    proc HashOf {meta} {
        expr {$meta eq "" ? "" : [dict getdef $meta hash ""]}
    }

    method Updated {jid} {
        $client emit cover <Update> -jid $jid -hash [HashOf [$self Meta $jid]]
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
        $blob bytes [dict get $args -hash]
    }

    method visible {args} {
        $blob visible [jid norm [jid noquery [dict get $args -jid]]]
    }

    method invisible {args} {
        $blob invisible [jid norm [jid noquery [dict get $args -jid]]]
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
        $blob take $jid $hash
    }

    # ---- the cache ----

    method Meta {jid} {
        [$client store] module_get_text [$client account_id] cover_meta $jid
    }

    method MetaOp {jid hash mime bytes width height} {
        ::tacky::core::storage::op_module_put_text [$client account_id] cover_meta $jid \
            [dict create hash $hash type $mime bytes $bytes width $width height $height]
    }

    method PutMeta {jid hash mime bytes width height} {
        set old [$self Meta $jid]
        [$client store] commit [list [$self MetaOp $jid $hash $mime $bytes $width $height]]
        if {$old ne ""} { $blob release [dict get $old hash] $hash }
    }

    method Cache {jid hash data mime bytes width height} {
        set old [$self Meta $jid]
        [$client store] commit [list [$blob putOp $hash $data] \
            [$self MetaOp $jid $hash $mime $bytes $width $height]]
        if {$old ne ""} { $blob release [dict get $old hash] $hash }
    }

    # A JID's cover gone: its row dropped, the bytes unless another JID
    # names them, and the host told -- when there was one.
    method Forget {jid} {
        $blob forget $jid
        set old [$self Meta $jid]
        if {$old eq ""} return
        [$client store] commit [list \
            [::tacky::core::storage::op_module_delete [$client account_id] cover_meta $jid]]
        $blob release [dict get $old hash]
        $client emit cover <Update> -jid $jid -hash ""
    }
}
