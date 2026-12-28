
if 0 {
    tacky_avatar - manages XEP-0084 User Avatar support.

    Listens for avatar metadata PubSub notifications, auto-fetches
    avatar image data, caches the master image in SQLite, and emits
    events through the tacky event system. Resizing/cropping is the
    frontend's job: the backend stores and serves the master bytes as-is.

    XEP-0398 (own avatar only): on every <Ready>, our own bare JID's
    disco#info (pubsub.tcl asks it) is read for
    urn:xmpp:pep-vcard-conversion:0. When the server does
    not advertise it, publish/disable additionally mirrors the PEP
    avatar into vcard-temp (via tacky_vcard) for XEP-0153-only contacts;
    when it does, the server is trusted to do that conversion itself and
    we do not double-publish.

    Tacky API:
        tacky avatar metadata -acc $acc -jid $jid
            Returns metadata dict: hash type bytes width height
        tacky avatar data -acc $acc -hash $hash
            Returns raw master image bytes
        tacky avatar publish -acc $acc -data $bytes ?-type $mime? ?-width $w? ?-height $h? ?-png $pngBytes? ?-tag $tag? ?-command $cb? ?-onerror $ecb?
            Publish own avatar. Bytes are stored and sent as-is; the
            frontend prepares them (crop/scale/encode) before calling.
            -data of any -type but image/png needs -png beside it: XEP-0084
            has every avatar offer an image/png.
        tacky avatar disable -acc $acc ?-tag $tag? ?-command $cb? ?-onerror $ecb?
            Disable own avatar and drop the local copy
        tacky avatar cancel -acc $acc -tag $tag
            Cancel a pending -command callback by tag
        tacky avatar inject -acc $acc -jid $jid -data $bytes ?-type $mime? ?-width $w? ?-height $h?
            Seed the local cache for any JID without touching the network.
            Empty -data clears. Returns the hash.
        tacky avatar visible -acc $acc -jid $jid
            Mark a JID as shown: its avatar is kept current, and every mark
            re-emits <Update> for what the cache already holds. A contact
            with nothing cached is asked once (its metadata node, then its
            vCard), a few at a time.
        tacky avatar invisible -acc $acc -jid $jid
            Drop the mark. An unmarked JID's new hash is parked, not fetched.
        tacky avatar refresh -acc $acc -jid $jid
            Re-read a JID's metadata node instead of trusting the cached hash.

    Profile styles: the installation setting profile_styles at 0 (client.tcl
    ProfileStylesChanged) leaves every avatar but our own alone: no
    urn:xmpp:avatar:metadata+notify in our caps, and a contact's, a room's
    or an occupant's avatar is neither asked (metadata, data, url, vCard,
    a probe, a refresh: refresh answers "" without asking) nor taken from
    a notification, a presence's XEP-0153 hash or an answer still on its
    way. Turning it off drops every such row and its bytes, each told as
    <Update> -hash ""; turning it on asks again for the JIDs shown, and
    the server's +notify brings the rest. inject is the host's own and
    stays open.

    Events:
        tacky listen avatar <Update> -acc ...
            Payload: -jid <bare-jid> -hash <sha1>
                  (-hash "" when the avatar was removed)
        tacky listen avatar <Progress> -acc ...
            Payload: -acc <bare-jid> -message <status string>
}

tacky::type tacky_avatar {

    # XEP-0398: when the server advertises this on our own bare JID, it
    # mirrors our PEP avatar into vcard-temp itself, so we don't have to.
    typevariable PEP_VCARD_CONVERSION_FEATURE urn:xmpp:pep-vcard-conversion:0

    # The largest image kept for anyone else, PEP or vCard.  Avatars are a
    # few kilobytes to a few hundred; anything past this is refused rather
    # than decoded and stored.
    typevariable MaxBytes 1048576
    # The image types a peer's avatar may have: raster formats a host can
    # draw without running anything. An SVG (script, external loads) or any
    # other type is no avatar.
    typevariable Mimes {image/png image/jpeg image/webp image/gif image/avif}
    # The renditions besides the picked one a metadata item's other <info/>s
    # may name that are kept to try (NextRendition).
    typevariable MaxAlternates 4

    # The largest image we publish ourselves: 72 KiB, which keeps its data
    # item's stanza (base64, a third larger) under 100 KiB, as modern XMPP
    # asks (docs.modernxmpp.org client protocol, User Profiles). Scaling or
    # compressing to fit is the host's; a larger one is refused.
    typevariable PublishMaxBytes 73728

    # Hashes parked for JIDs not on screen (OnVCardPresence), most of them
    # room occupants: an entry per room@muc/nick that announced one, which
    # nick or photo cycling in a big room would grow for the whole
    # session. An occupant's goes when it leaves or
    # changes nick; past this many the oldest goes, and a JID shown later
    # without its parked hash only waits for its next presence. 512 covers
    # the occupants of the rooms a user keeps open.
    typevariable MaxPendingVCard 512

    variable client
    # The installation's profile_styles (ProfileStyles): 0 leaves every
    # avatar but ours alone.
    variable Styles 1
    variable VisibleJids
    variable PendingVCardHash
    variable PendingPubSubHash
    variable RefetchedHash
    # JID -> the XEP-0153 hash its vCard was asked for under, this
    # connection (FetchVCardFor): the same hash announced again is not asked
    # again, whatever the answer was. A vCard with no photo, or one whose
    # photo is not the hash, stores nothing, and every presence repeating
    # the hash would ask again. Bounded by MaxPendingVCard like the
    # parked hashes.
    variable VCardAsked
    # The JIDs whose vCard is on its way, each with the hash it was asked
    # for ("" when none was named: a join's ensureVCard, a 104's recheck):
    # one get at a time for one wish, however many paths ask meanwhile (a
    # room's join, its x:update, a 104's disco#info), the answer serving
    # them all. A hash announced while a get for
    # another is out is asked once the answer shows another photo.
    variable VCardInFlight {}
    # A vCard fetch that failed for a passing reason (a wait-type error, our
    # IQ layer's timeout, the peer's server unreachable) is asked again after
    # VCardRetryMs, doubling, VCardRetries times, while its hash is still the
    # one announced (VCardAsked would keep it from being asked again until
    # the next connection). JID -> {tries N token T}.
    variable VCardRetry
    typevariable VCardRetryMs 30000
    typevariable VCardRetries 3
    typevariable VCardPassing {remote-server-timeout remote-server-not-found
        internal-server-error resource-constraint service-unavailable}
    variable ActiveTags
    # {jid hash} -> 1 for a data fetch on its way (FetchData): the same
    # metadata told again before the bytes landed -- Prosody notifies a
    # contact's publish twice, to our bare and our full JID -- asks nothing
    # more, so an image is fetched once per (jid, hash).
    variable DataAsked {}
    # jid -> the other renditions of its current metadata in the data node,
    # each {hash type bytes width height}, tried in order when the picked
    # one is not there (NextRendition).
    variable Alternates {}
    # How many items our own data node was found to keep (OnDataKept), ""
    # while unknown: a server forcing fewer than our renditions (ejabberd's
    # force_node_config, max_items 1, which takes the configuration we ask
    # and keeps its own) has the next publishes of the session send the PNG
    # alone.
    variable DataKeeps ""

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        array set VisibleJids {}
        set PendingVCardHash [dict create]
        set PendingPubSubHash [dict create]
        set RefetchedHash [dict create]
        set VCardAsked [dict create]
        set VCardRetry [dict create]
        array set ActiveTags {}
        # A stranger's metadata is not taken (pubsub.tcl, -contacts): it
        # would put its picture on its first message's chat row.
        $client pubsub handler urn:xmpp:avatar:metadata -contacts \
            [mymethod OnMetadataNotification]
        $client pubsub old urn:xmpp:avatar:metadata ask
        set Styles [$client profileStyles]
        if {$Styles} { $client caps addFeature urn:xmpp:avatar:metadata+notify }
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self muc:<Unavailable> [mymethod OnOccupantGone]
        $client bus subscribe $self muc:<NickChanged> [mymethod OnOccupantNick]
        $client bus subscribe $self muc:<Left> [mymethod OnRoomLeft]
        # A destroyed room is left too, told as <Destroyed> alone.
        $client bus subscribe $self muc:<Destroyed> [mymethod OnRoomLeft]
        if {[$client kind] eq "client"} {
            $client bus subscribe $self roster:<Changed> [mymethod OnRosterIn]
        }
    }

    # Whether $jid's avatar is left alone: profile styles off and $jid
    # (a contact, a room, an occupant room@muc/nick) not our own bare JID.
    method Ignored {jid} {
        expr {!$Styles && [jid norm [jid bare $jid]] ne [$client bare]}
    }

    # profile_styles flipped (client.tcl ProfileStylesChanged, which sends
    # our presence once after). Off: +notify out of our caps, what is
    # parked or asked of others forgotten, and every row but our own
    # dropped with its bytes, told as <Update> -hash "". On: +notify back,
    # and the JIDs shown are asked again (a probe).
    method ProfileStyles {on} {
        set Styles [expr {!!$on}]
        if {$Styles} {
            $client caps addFeature urn:xmpp:avatar:metadata+notify
            $self ProbeShown
            return
        }
        $client caps removeFeature urn:xmpp:avatar:metadata+notify
        set me [$client bare]
        foreach v {PendingVCardHash PendingPubSubHash RefetchedHash VCardAsked Alternates} {
            dict for {jid _} [set $v] {
                if {[$self Ignored $jid]} { dict unset $v $jid }
            }
        }
        $self CancelVCardRetries
        set EnsureAsked {}
        set UrlQueue [lmap q $UrlQueue { if {[$self Ignored [lindex $q 0]]} continue; set q }]
        # Asked again once on: a probe still out is ProbeDone's.
        dict for {jid state} $Probed {
            if {$state ne "asking" && [$self Ignored $jid]} { dict unset Probed $jid }
        }
        set ProbeQueue [lmap jid $ProbeQueue { if {[$self Ignored $jid]} continue; set jid }]
        set acc [$client account_id]
        set ops {}
        set gone {}
        set olds {}
        foreach {key value} [[$client store] module_prefix $acc avatar_meta] {
            if {![$self Ignored $key]} continue
            lappend ops [::tacky::core::storage::op_module_delete $acc avatar_meta $key]
            lappend gone $key
            set meta [encoding convertfrom utf-8 $value]
            if {[dict exists $meta hash]} { lappend olds [dict get $meta hash] }
        }
        if {![llength $ops]} return
        [$client store] commit $ops
        $self ReleaseAll [lsort -unique $olds]
        foreach jid $gone { $client emit avatar <Update> -jid $jid -hash "" }
    }

    # An occupant gone, or gone from its old nick: nothing parked for that
    # room@muc/nick will be shown.
    method OnOccupantGone {args} {
        set jid [jid norm "[dict get $args -jid]/[dict get $args -nick]"]
        dict unset PendingVCardHash $jid
    }

    method OnOccupantNick {args} {
        set jid [jid norm "[dict get $args -jid]/[dict get $args -oldNick]"]
        dict unset PendingVCardHash $jid
    }

    # We left a room: its occupants' metadata goes with it (their
    # room@muc/nick names nobody once we are out), and the bytes no other
    # JID names. Every occupant marked visible would otherwise leave an
    # avatar_meta row for ever, and Release walks every row.
    method OnRoomLeft {args} {
        set room [jid norm [dict get $args -jid]]
        set ops {}
        set olds {}
        dict for {jid _} $PendingVCardHash {
            if {[string first "$room/" $jid] == 0} { dict unset PendingVCardHash $jid }
        }
        foreach {key value} [[$client store] module_prefix [$client account_id] avatar_meta "$room/"] {
            lappend ops [::tacky::core::storage::op_module_delete [$client account_id] avatar_meta $key]
            set meta [encoding convertfrom utf-8 $value]
            if {[dict exists $meta hash]} { lappend olds [dict get $meta hash] }
        }
        if {![llength $ops]} return
        [$client store] commit $ops
        $self ReleaseAll [lsort -unique $olds]
    }

    # Release for several hashes with one walk.
    method ReleaseAll {olds} {
        if {![llength $olds]} return
        set named [dict create]
        foreach {key value} [[$client store] module_prefix [$client account_id] avatar_meta] {
            set meta [encoding convertfrom utf-8 $value]
            if {[dict exists $meta hash]} { dict set named [dict get $meta hash] 1 }
        }
        set ops {}
        foreach old $olds {
            if {$old eq "" || [dict exists $named $old]} continue
            lappend ops [::tacky::core::storage::op_module_delete [$client account_id] avatar_data $old]
        }
        if {[llength $ops]} { [$client store] commit $ops }
    }

    # VisibleJids survives: it tracks what the frontend displays, not the session.
    method OnDisconnect {args} {
        set PendingVCardHash [dict create]
        set PendingPubSubHash [dict create]
        set RefetchedHash [dict create]
        set VCardAsked [dict create]
        set VCardInFlight {}
        set DataAsked {}
        set DataKeeps ""
        set UrlQueue {}
        $self ProbesDropped
        $self CancelVCardRetries
        array unset ActiveTags
    }

    destructor {
        catch {$self CancelVCardRetries}
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler urn:xmpp:avatar:metadata}
    }

    # Return avatar metadata for a JID
    tackymethod metadata {args} {
        set jid [jid norm [jid noquery [dict get $args -jid]]]
        set meta [$self Meta $jid]
        if {$meta ne ""} {
            return [list hash [dict get $meta hash] type [dict get $meta type] \
                        bytes [dict get $meta bytes] \
                        width [dict get $meta width] height [dict get $meta height]]
        }
        return {}
    }

    # Get raw avatar image bytes by hash
    tackymethod data {args} {
        set hash [dict get $args -hash]
        [$client store] module_get [$client account_id] avatar_data $hash
    }

    # Fetch vCard avatar for a JID if not already cached, nor known to have
    # none: a room joined at every connect whose vCard has no PHOTO (or that
    # has no vCard) was asked for it at every join up to 1.2.0-beta2, one vCard
    # per room per connect. What it has is kept in the avatar_none rows
    # (module avatar_none, key the JID); a room that gets an avatar says so
    # (its disco#info's muc#roominfo_avatarhash, a status 104, a presence's
    # vcard-temp:x:update), and those fetch whatever this kept.
    variable EnsureAsked {}
    method ensureVCard {jid} {
        set jid [jid norm $jid]
        if {[$self Ignored $jid]} return
        if {[$self Meta $jid] ne ""} return
        if {[[$client store] module_get_text [$client account_id] avatar_none $jid] ne ""} return
        dict set EnsureAsked $jid 1
        $self FetchVCard $jid
    }

    # What an ensureVCard fetch found: $none 1, no avatar there (kept), 0 one.
    method EnsureAnswered {jid none} {
        if {![dict exists $EnsureAsked $jid]} return
        dict unset EnsureAsked $jid
        set acc [$client account_id]
        if {$none} {
            [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                $acc avatar_none $jid [tacky::clock seconds]]]
        } else {
            [$client store] commit [list [::tacky::core::storage::op_module_delete \
                $acc avatar_none $jid]]
        }
    }

    # Publish own avatar. -data is stored and sent verbatim - the frontend
    # crops/scales/encodes before calling. -type/-width/-height describe those
    # bytes and are advertised in the XEP-0084 <info>. XEP-0084 has every
    # avatar carry an image/png: -data that is not one needs -png, the same
    # picture as a PNG, published beside it (and it is the PNG's hash that
    # names the avatar: the metadata item id, the cache, <Update>).
    method publish {args} {
        $client RefuseAnonymous "publish an avatar"
        array set opts {-type image/png -width "" -height "" -png "" \
                        -command "" -onerror "" -tag ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client avatar publish $opts(-command) $opts(-onerror)]
        if {$opts(-tag) ne ""} {
            set ActiveTags($opts(-tag)) 1
        }
        # A failure before the wire still owes the caller an answer.
        if {[catch {$self StartPublish [array get opts]} err]} {
            $self Answer $opts(-tag) $opts(-onerror) $err
        }
    }

    method StartPublish {optList} {
        array set opts $optList
        set acc $opts(-acc)
        if {$opts(-data) eq ""} { error "avatar publish: -data is required" }

        # One rendition per <info/> and data item, the PNG first.
        set renditions {}
        if {$opts(-type) ne "image/png"} {
            if {$opts(-png) eq ""} {
                error "avatar publish: XEP-0084 needs an image/png; -data is\
                    $opts(-type), so give the PNG as -png"
            }
            lappend renditions [Rendition $opts(-png) image/png "" ""]
        }
        lappend renditions [Rendition $opts(-data) $opts(-type) \
            $opts(-width) $opts(-height)]
        foreach r $renditions {
            if {[dict get $r bytes] > $PublishMaxBytes} {
                jlog warn "avatar publish: a [dict get $r type] of [dict get $r bytes] bytes\
                    refused, over the $PublishMaxBytes-byte cap"
                return -code error -errorcode {TACKY AVATAR TOO_LARGE} \
                    "avatar publish: the [dict get $r type] is [dict get $r bytes] bytes,\
                    over the [expr {$PublishMaxBytes / 1024}] KiB an avatar may have;\
                    scale or compress it first"
            }
        }
        set png [lindex $renditions 0]
        if {[::tacky::xmpp::isint $DataKeeps] && $DataKeeps < [llength $renditions]} {
            jlog inform "avatar publish: the data node keeps $DataKeeps item(s); the PNG alone goes out"
            set renditions [list $png]
        }

        # Always chain: data IQs -> wait for each result -> metadata IQ.
        # Publishing metadata before the server confirms data storage
        # causes races on ejabberd/MongooseIM where subscribers try to
        # fetch data that isn't committed yet.
        #
        # The data items go out the PNG last: a node that keeps fewer items
        # than we publish (ejabberd's PEP default is max_items 1, and a
        # server may refuse the max_items we ask for below) evicts the
        # oldest, and the one every reader of the metadata wants is the one
        # left. The <info/>s keep the PNG first.
        set publishCtx [list acc $acc renditions $renditions png $png \
            order [lreverse $renditions]]
        $client emit avatar <Progress> -acc $acc -message "Uploading avatar data..."
        # The whole of it in one turn of the line our card's changes wait in
        # (vcard.tcl InLine): Prosody (mod_vcard_legacy) answers a card set
        # by emptying both avatar nodes and publishing the PHOTO in the
        # card, so a nickname set between our data and our metadata took the
        # new picture's data away. One waiting as the stream ends goes out
        # on the next.
        $client vcard InLine \
            [mymethod PublishData $publishCtx 0 $opts(-tag) $opts(-command) $opts(-onerror)] \
            [mymethod Answer $opts(-tag) $opts(-onerror)]
    }

    # The access model our profile visibility gives the avatar's nodes
    # (vcard set_visibility), none until one is chosen.
    method AccessFields {} {
        if {[catch {$client vcard PictureFields} f]} { return {} }
        return $f
    }

    # {data type bytes hash width height} of one image.
    proc Rendition {data mime width height} {
        dict create data $data type $mime bytes [string length $data] \
            hash [::tacky::xmpp::sha1hex $data] width $width height $height
    }

    # The <info/> of a rendition: id its SHA-1, bytes, type, and the size
    # when the caller gave one (XEP-0084 §4.2.1).
    proc InfoAttrs {r} {
        set attrs [list -bytes [dict get $r bytes] -id [dict get $r hash] \
            -type [dict get $r type]]
        foreach k {width height} {
            if {[dict get $r $k] ne ""} { lappend attrs -$k [dict get $r $k] }
        }
        return $attrs
    }

    # Data item $i of the renditions in publish order, id = its SHA-1,
    # base64 without breaks. Several renditions ask the node to keep as many
    # items (pubsub#max_items, beside the access model): ejabberd's PEP
    # nodes keep one by default, and the second item would evict the PNG
    # the metadata names. A node already configured
    # otherwise answers precondition-not-met, which pubsub's publishItem
    # recovers by configuring it.
    method PublishData {publishCtx i tag command onerror} {
        set order [dict get $publishCtx order]
        set r [lindex $order $i]
        set fields [$self AccessFields]
        if {[llength $order] > 1} {
            lappend fields pubsub#max_items [llength $order]
        }
        set base64Data [binary encode base64 -maxlen 0 [dict get $r data]]
        $client pubsub publishItem urn:xmpp:avatar:data [j item -id [dict get $r hash] {
            j data -ns urn:xmpp:avatar:data -body $base64Data
        }] $fields [list $client vcard Step \
            [mymethod OnDataPublished $publishCtx $i $tag $command $onerror] [mymethod Answer $tag $onerror]]
    }

    method OnDataPublished {publishCtx i tag command onerror stanza} {
        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "error"} {
            $client vcard Over [mymethod Answer $tag $onerror] \
                [stanza_error_text $stanza -or "Avatar data publish failed"]
            return
        }
        set renditions [dict get $publishCtx renditions]
        if {$i + 1 < [llength [dict get $publishCtx order]]} {
            $self PublishData $publishCtx [expr {$i + 1}] $tag $command $onerror
            return
        }
        # Several renditions: whether the node kept them all is read back
        # from its configuration, since a server may take the max_items we
        # asked and keep its own (ejabberd's force_node_config); the PNG,
        # published last, is what such a node holds, and the metadata then
        # names it alone.
        if {[llength $renditions] > 1} {
            $client iq request -type get \
                -payload [j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                    j configure -node urn:xmpp:avatar:data
                }] -command [list $client vcard Step \
                    [mymethod OnDataKept $publishCtx $tag $command $onerror] [mymethod Answer $tag $onerror]]
            return
        }
        $self PublishMetadata $publishCtx $tag $command $onerror
    }

    # The data node's configuration after a publish of several renditions:
    # a max_items under their count leaves the PNG alone in the node (and
    # in the metadata), and is remembered for the session. No form, or no
    # number in it, changes nothing.
    method OnDataKept {publishCtx tag command onerror stanza} {
        set kept ""
        if {[xsearch $stanza -get @type] eq "result"} {
            foreach f [xsearch $stanza pubsub configure x field] {
                if {[xsearch $f -get @var] eq "pubsub#max_items"} {
                    set kept [string trim [xsearch $f value -get body]]
                }
            }
        }
        set renditions [dict get $publishCtx renditions]
        if {[::tacky::xmpp::isint $kept] && $kept < [llength $renditions]} {
            jlog inform "avatar publish: the data node keeps $kept item(s), not\
                [llength $renditions]; the metadata names the PNG alone"
            set DataKeeps $kept
            dict set publishCtx renditions [list [dict get $publishCtx png]]
        }
        $self PublishMetadata $publishCtx $tag $command $onerror
    }

    # Whether our server writes the card's PHOTO from the metadata itself.
    # Asked each time: a resumed stream knows it without being told again.
    # Not known yet, we write the PHOTO, the picture the server has too.
    method Converts {} {
        expr {[$client pubsub ownFeature $PEP_VCARD_CONVERSION_FEATURE] eq "supported"}
    }

    # Ends the turn of the line that `publish` took.
    method PublishMetadata {publishCtx tag command onerror} {
        set renditions [dict get $publishCtx renditions]
        set acc [dict get $publishCtx acc]
        $client emit avatar <Progress> -acc $acc -message "Updating metadata..."
        # The metadata item id is the PNG's SHA-1 (XEP-0084 §4.2).
        $client pubsub publishItem urn:xmpp:avatar:metadata \
            [j item -id [dict get $publishCtx png hash] {
                j metadata -ns urn:xmpp:avatar:metadata {
                    foreach r $renditions { j info {*}[InfoAttrs $r] }
                }
            }] [$self AccessFields] [list $client vcard Over \
                [mymethod OnPublishComplete $publishCtx $tag $command $onerror]]
    }

    method OnPublishComplete {publishCtx tag command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            $self Answer $tag $onerror \
                [stanza_error_text $stanza -or "Avatar publish failed"]
            return
        }
        # Cache locally and emit update so UI reflects the change
        # immediately, without waiting for the server PEP echo: the PNG, as
        # every reader of the metadata picks it.
        set jid [dict get $publishCtx acc]
        set png [dict get $publishCtx png]
        set hash [dict get $png hash]
        set rawData [dict get $png data]
        $self Cache $jid $hash $rawData image/png [dict get $png bytes] \
            [dict get $png width] [dict get $png height] pubsub
        $client emit avatar <Update> -jid $jid -hash $hash
        if {![$self Converts]} {
            $client vcard set_photo -type image/png -data $rawData
        } else {
            # The server writes the PHOTO: our copy and presence follow.
            $client vcard reread [lmap r [dict get $publishCtx renditions] {dict get $r hash}]
        }
        $self Answer $tag $command ""
    }

    # Disable own avatar: publish an empty <metadata/>.
    method disable {args} {
        array set opts {-command "" -onerror "" -tag ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client avatar disable $opts(-command) $opts(-onerror)]
        if {$opts(-tag) ne ""} {
            set ActiveTags($opts(-tag)) 1
        }
        if {[catch {$self StartDisable [array get opts]} err]} {
            $self Answer $opts(-tag) $opts(-onerror) $err
        }
    }

    # The completion handler is unconditional: it drops the local copy.
    method StartDisable {optList} {
        array set opts $optList
        $client vcard InLine [mymethod SendDisable $opts(-tag) $opts(-command) $opts(-onerror)] \
            [mymethod Answer $opts(-tag) $opts(-onerror)]
    }

    method SendDisable {tag command onerror} {
        $client pubsub publishItem urn:xmpp:avatar:metadata [j item {
            j metadata -ns urn:xmpp:avatar:metadata
        }] {} [list $client vcard Over [mymethod OnDisableComplete $tag $command $onerror]]
    }

    method OnDisableComplete {tag command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            $self Answer $tag $onerror \
                [stanza_error_text $stanza -or "Avatar disable failed"]
            return
        }
        $self Forget [$client bare]
        if {![$self Converts]} {
            $client vcard clear_photo
        } else {
            $client vcard reread
        }
        $self Answer $tag $command ""
    }

    # Drop a JID's avatar and tell the frontend, but only if there was one:
    # a JID with no cached avatar has nothing to update.
    method Forget {jid} {
        dict unset Alternates $jid
        lassign [$self CachedRow $jid] old
        set had [expr {$old ne ""}]
        [$client store] commit [list [::tacky::core::storage::op_module_delete [$client account_id] \
            avatar_meta $jid]]
        $self Release $old
        if {$had} {
            $client emit avatar <Update> -jid $jid -hash ""
        }
    }

    # Run a -command/-onerror prefix unless the call was cancelled by tag.
    method Answer {tag callback message} {
        if {$callback eq ""} return
        if {$tag ne "" && ![info exists ActiveTags($tag)]} return
        {*}$callback $message
    }

    method cancel {args} {
        unset -nocomplain ActiveTags([dict get $args -tag])
    }

    # Seed the cache for any JID with no server round-trip: writes the rows a
    # PEP arrival would. Empty -data clears. Bytes stored verbatim.
    tackymethod inject {args} {
        array set opts {-data "" -type image/png -width "" -height ""}
        array set opts $args
        set jid [jid norm [jid noquery [dict get $args -jid]]]
        set rawData $opts(-data)

        if {$rawData eq ""} {
            $self Forget $jid
            return ""
        }

        set hash [::tacky::xmpp::sha1hex $rawData]
        set bytes [string length $rawData]
        set type_ $opts(-type)
        set width $opts(-width)
        set height $opts(-height)
        # pubsub so an injected avatar outranks vCard presence, like a real one.
        $self Cache $jid $hash $rawData $type_ $bytes $width $height pubsub
        $client emit avatar <Update> -jid $jid -hash $hash
        return $hash
    }

    method OnMetadataNotification {stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        if {[$self Ignored $from]} return
        # Its node told us: not asked (Probe); one queued is dropped.
        if {[dict getdef $Probed $from ""] in {"" queued}} {
            dict set Probed $from done
        }
        # The metadata node deleted or purged, or its current item retracted,
        # leaves no avatar, as an empty <metadata/> does (XEP-0084 §4.5):
        # Dino 0.5.1 removes its avatar by deleting the node.
        if {[llength [xsearch $stanza event delete]] || [llength [xsearch $stanza event purge]]} {
            $self Forget $from
            return
        }
        set gone [xsearch $stanza event items retract -gather @id]
        if {[llength $gone]} {
            lassign [$self CachedRow $from] hash source
            if {$hash ne "" && $source eq "pubsub" && $hash in [lmap id $gone { string tolower $id }]} {
                $self Forget $from
            }
            if {![llength [xsearch $stanza event items item]]} return
        }
        $self ProcessMetadata $from $stanza
    }

    # Shared by PEP notifications (<event> wrapper) and the IQ result of a
    # forced refresh (<pubsub> wrapper); the <metadata><info> shape is identical.
    # The owning JID is passed in rather than read from @from, since a refresh
    # result may omit it.
    method ProcessMetadata {from stanza} {
        if {[$self Ignored $from]} return
        set meta [lindex [xsearch $stanza event items item metadata] 0]
        if {$meta eq ""} {
            set meta [lindex [xsearch $stanza pubsub items item metadata] 0]
        }
        # No <metadata> element at all (e.g. a refresh against a JID with no PEP
        # avatar node): leave any existing cached avatar untouched.  A real
        # disable carries an empty-but-present <metadata/>, handled below.
        if {$meta eq ""} return

        # Empty metadata means the avatar was disabled.
        set infos [xsearch $meta info]
        if {[llength $infos] == 0} {
            $self Forget $from
            return
        }
        set infos [lmap i $infos {
            if {[string tolower [xsearch $i -get @type]] ni $Mimes} continue
            set i
        }]
        if {![llength $infos]} {
            jlog inform "avatar: $from's metadata names no image type we take ([join $Mimes {, }]); no avatar"
            $self Forget $from
            return
        }
        set info [PickInfo $infos]

        lassign [xsearch $info -get {@id @type @bytes @width @height @url}] \
            hash type_ bytes width height url
        # The id is the image's SHA-1 in hex (XEP-0084 §4.2.1), and it is
        # what the bytes are stored under - shared by every JID naming it - and
        # what a frontend builds a path from.  Anything else is not an id.
        set hash [string tolower $hash]
        if {![regexp {^[0-9a-f]{40}$} $hash]} {
            jlog error "Dropping avatar metadata from '$from' with id '$hash'" \
                -stanza $stanza
            return
        }

        # The schema's ints: a value that is not a size is no size.
        foreach v {bytes width height} {
            if {![regexp {^[0-9]{1,9}$} [set $v]]} { set $v "" }
        }
        if {$bytes ne "" && $bytes > $MaxBytes} {
            jlog error "Dropping avatar metadata from '$from': $bytes bytes\
                is over the $MaxBytes cap"
            return
        }

        # The other renditions in the data node, in their order: a fetch of
        # the picked one the node no longer holds (an ejabberd PEP node
        # keeping one item evicts all but the newest) takes the next. At
        # most MaxAlternates of them: each costs an ask by id.
        set others {}
        foreach i $infos {
            if {[llength $others] >= $MaxAlternates} break
            if {$i eq $info} continue
            set alt [AltInfo $i]
            if {$alt eq "" || [dict get $alt hash] eq $hash} continue
            if {[dict get $alt hash] in [lmap a $others { dict get $a hash }]} continue
            lappend others $alt
        }
        dict set Alternates $from $others

        # Upsert metadata; a url says where the bytes are when they are not
        # in the data node (XEP-0084 §4.2.1).
        $self PutMeta $from $hash $type_ $bytes $width $height pubsub $url

        # Check if data already cached
        if {[$self HasBytes $hash]} {
            $client emit avatar <Update> -jid $from -hash $hash
        } elseif {[$self IsVisible $from]} {
            $self FetchData $from $hash
        } else {
            dict set PendingPubSubHash $from $hash
        }
    }

    # The <info/> to fetch of several renditions (XEP-0084 §4.2.1): the
    # image/png every publisher must offer, from the data node (no url);
    # else any rendition in the data node; else one over HTTPS, the PNG
    # first. The first of each kind wins.
    proc PickInfo {infos} {
        foreach want {{png 0} {any 0} {png 1} {any 1}} {
            lassign $want kind byUrl
            foreach info $infos {
                set url [xsearch $info -get @url]
                if {($url ne "") != $byUrl} continue
                if {$byUrl && ![string match -nocase https://* $url]} continue
                if {$kind eq "png" && [xsearch $info -get @type] ne "image/png"} continue
                return $info
            }
        }
        # Nothing fetchable (a url that is not https): the first, which
        # names the avatar and fetches nothing.
        return [lindex $infos 0]
    }

    # An <info/> naming an item of the data node, as {hash type bytes width
    # height}: "" for one with a url, an id that is not a SHA-1 or a size
    # over MaxBytes.
    proc AltInfo {info} {
        lassign [xsearch $info -get {@id @type @bytes @width @height @url}] \
            hash type_ bytes width height url
        set hash [string tolower $hash]
        if {$url ne "" || ![regexp {^[0-9a-f]{40}$} $hash]} { return "" }
        foreach v {bytes width height} {
            if {![regexp {^[0-9]{1,9}$} [set $v]]} { set $v "" }
        }
        if {$bytes ne "" && $bytes > $MaxBytes} { return "" }
        dict create hash $hash type $type_ bytes $bytes width $width height $height
    }

    # The rendition of $jid's current metadata whose id is $hash, other than
    # the picked one, or "".
    method Alternate {jid hash} {
        foreach a [dict getdef $Alternates $jid {}] {
            if {[dict get $a hash] eq $hash} { return $a }
        }
        return ""
    }

    # Membership, not a count: the frontend collapses every tracker of a JID
    # into one mark.  Every mark primes, not only the first: a frontend rebuilt
    # over a backend that kept running - the ordinary Android lifecycle - has no
    # other way back to what the cache holds.
    method visible {args} {
        set jid [jid norm [jid noquery [dict get $args -jid]]]
        set VisibleJids($jid) 1
        if {[$self Ignored $jid]} return

        set fetching 0
        if {[dict exists $PendingVCardHash $jid]} {
            set hash [dict get $PendingVCardHash $jid]
            dict unset PendingVCardHash $jid
            if {[dict getdef $VCardAsked $jid ""] ne $hash} {
                $self FetchVCardFor $jid $hash
                set fetching 1
            }
        }
        if {[dict exists $PendingPubSubHash $jid]} {
            set hash [dict get $PendingPubSubHash $jid]
            dict unset PendingPubSubHash $jid
            $self FetchData $jid $hash
            set fetching 1
        }
        if {!$fetching} {
            $self PrimeFromCache $jid
            $self MaybeProbe $jid
        }
    }

    # ---- asking a shown contact's node (Probe) ----
    #
    # A server pushes a contact's last metadata item (+notify) when the
    # contact's presence comes, and an offline contact sends none: ejabberd
    # 26.09 pushes nothing for it at sign-in, so a contact offline since
    # before this session and absent from the cache had no picture at all,
    # though a get of its metadata node answers the item (an AV lane's
    # 200-contact roster, 2026-11-29). A shown contact (a bare JID in the
    # roster, or our own) that has no avatar row is asked once: its
    # urn:xmpp:avatar:metadata node (an item goes the way a notification
    # does, ProcessMetadata, which fetches and verifies the bytes and emits
    # <Update>), and when the node has no avatar, its vCard (XEP-0153's
    # PHOTO, OnVCardResult). What was asked is remembered for as long as
    # this client lives, the answer whatever it was, so a list scrolled
    # back and forth, or a reconnect, asks nothing again; a JID whose node
    # this session told of (a notification) is never asked. Room occupants
    # (room@muc/nick) and rooms are left alone: an occupant's avatar is
    # its presence's vCard hash, a room's the vCard its join asks
    # (ensureVCard).
    #
    # At most MaxProbes asks are out at once, the rest wait in ProbeQueue,
    # the JID marked last first (the rows on screen now); one no longer
    # shown when its turn comes is dropped, and asked if it is shown again.
    typevariable MaxProbes 3
    # JID -> queued, asking or done. Queued and asking go with the
    # connection (OnDisconnect); done stays.
    variable Probed {}
    variable ProbeQueue {}
    variable ProbesOut 0
    # Bumped by each disconnect: an answer for an older connection is not
    # this one's.
    variable ProbeGen 0

    method MaybeProbe {jid} {
        if {[string first / $jid] >= 0} return
        if {[$self Ignored $jid]} return
        set state [dict getdef $Probed $jid ""]
        if {$state eq "queued"} {
            # Marked again: to the front.
            set at [lsearch -exact $ProbeQueue $jid]
            if {$at > 0} {
                set ProbeQueue [linsert [lreplace $ProbeQueue $at $at] 0 $jid]
            }
            return
        }
        if {$state ne ""} return
        if {![$self Probeable $jid]} return
        dict set Probed $jid queued
        set ProbeQueue [linsert $ProbeQueue 0 $jid]
        $self PumpProbes
    }

    # Whether $jid is one to ask now: no row, no fetch already after its
    # picture, a contact, and a session up to ask over.
    method Probeable {jid} {
        if {[lindex [$self CachedRow $jid] 0] ne ""} { return 0 }
        if {[dict exists $VCardAsked $jid] || [dict exists $VCardInFlight $jid]} { return 0 }
        if {[catch {$client conn state} st] || $st ne "connected"} { return 0 }
        if {[catch {$client pubsub IsContact $jid} ok] || !$ok} { return 0 }
        return 1
    }

    method PumpProbes {} {
        while {$ProbesOut < $MaxProbes && [llength $ProbeQueue]} {
            set jid [lindex $ProbeQueue 0]
            set ProbeQueue [lrange $ProbeQueue 1 end]
            if {[dict getdef $Probed $jid ""] ne "queued"} continue
            if {![$self IsVisible $jid]} {
                dict unset Probed $jid
                continue
            }
            if {![$self Probeable $jid]} {
                # Its picture came meanwhile, or it is no contact now; a
                # session gone is OnDisconnect's.
                dict set Probed $jid done
                continue
            }
            dict set Probed $jid asking
            incr ProbesOut
            $client iq request -to $jid -payload \
                [j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:avatar:metadata -max_items 1
                }] -command [mymethod OnProbeMeta $ProbeGen $jid]
        }
    }

    method ProbeDone {gen jid} {
        if {$gen != $ProbeGen} return
        dict set Probed $jid done
        incr ProbesOut -1
        $self PumpProbes
    }

    # The metadata node's answer: an avatar there is taken as a
    # notification's; no node, no item, or an empty <metadata/> asks the
    # vCard, unless a picture came meanwhile.
    method OnProbeMeta {gen jid stanza} {
        if {$gen != $ProbeGen} return
        if {[$self Ignored $jid]} {
            # Turned off while it was out: asked again once on.
            $self ProbeDone $gen $jid
            dict unset Probed $jid
            return
        }
        if {[xsearch $stanza -get @type] eq "result"
                && [llength [xsearch $stanza pubsub items item metadata info]]} {
            $self ProcessMetadata $jid $stanza
            $self ProbeDone $gen $jid
            return
        }
        if {[lindex [$self CachedRow $jid] 0] ne ""
                || [dict exists $VCardInFlight $jid]} {
            $self ProbeDone $gen $jid
            return
        }
        dict set VCardInFlight $jid [dict getdef $VCardAsked $jid ""]
        $client iq request -to $jid -payload [j vCard -ns vcard-temp] \
            -command [mymethod OnProbeVCard $gen $jid]
    }

    method OnProbeVCard {gen jid stanza} {
        if {$gen != $ProbeGen} return
        $self OnVCardResult $jid $stanza
        # A server that could not be reached says nothing of a picture.
        if {([xsearch $stanza -get @type] eq "result" && [xsearch $stanza vCard PHOTO BINVAL -get body] eq "")
                || ([xsearch $stanza -get @type] eq "error"
                    && [dict get [stanza_error $stanza] condition] in {item-not-found service-unavailable})} {
            dict set NoPicture $jid 1
        }
        $self ProbeDone $gen $jid
    }

    # The contacts that said they have no picture, neither at their node nor
    # in the vCard (OnProbeVCard): jid -> 1.
    variable NoPicture {}
    # Those, for this session's client
    # after a lock (client.tcl SessionNotesLeave). A picture set meanwhile is
    # still seen: its event is sealed by the call tier and read at the unlock,
    # a vCard's comes with the presence, replayed then.
    method sessionNotes {} {
        set out {}
        foreach jid [dict keys $NoPicture] {
            if {![$self Ignored $jid] && [lindex [$self CachedRow $jid] 0] eq ""} { lappend out $jid }
        }
        return $out
    }
    method sessionTake {text} {
        foreach jid $text { if {![dict exists $Probed $jid]} { dict set Probed $jid done } }
        set NoPicture [dict create {*}[concat {*}[lmap jid $text { list $jid 1 }]]]
    }

    # What a connection asked and had not heard is asked on the next.
    method ProbesDropped {} {
        incr ProbeGen
        set ProbesOut 0
        set ProbeQueue {}
        dict for {jid state} $Probed {
            if {$state ne "done"} { dict unset Probed $jid }
        }
    }

    # Every shown JID not yet asked: a session up, or the roster in (a
    # first sign-in's marks come before the roster says who is a contact).
    method ProbeShown {} {
        foreach jid [array names VisibleJids] {
            if {[dict exists $Probed $jid]} continue
            $self MaybeProbe $jid
        }
    }

    method OnRosterIn {args} {
        if {[dict getdef $args -action ""] ne "clear"} return
        $self ProbeShown
    }

    # Contacts get a PEP re-push every connect; a room's vCard avatar is only
    # fetched on a cache miss at join, so without this a cached room avatar
    # never reaches the frontend again.
    method PrimeFromCache {jid} {
        if {[$self Ignored $jid]} return
        lassign [$self CachedRow $jid] hash source
        if {$hash eq ""} return
        if {[$self HasBytes $hash]} {
            $client emit avatar <Update> -jid $jid -hash $hash
            return
        }
        $self RefetchMissing $jid $hash $source
    }

    # A row whose bytes are missing is fetched rather than skipped.  The
    # metadata is written when the hash is announced and the bytes arrive after,
    # so a fetch that failed - or a process that ended in between - leaves an
    # entry naming an image nothing holds.  The pending-hash dicts are what would
    # normally re-ask, and they do not survive the session.  <Update> still waits
    # for the bytes: it is emitted from the fetch, as everywhere else.
    #
    # Once per session per hash, like those dicts: marks come round every time
    # the frontend rebuilds a list, while a row the server would not serve stays
    # unservable.
    method RefetchMissing {jid hash source} {
        if {[dict exists $RefetchedHash $jid]
            && [dict get $RefetchedHash $jid] eq $hash} return
        dict set RefetchedHash $jid $hash
        if {$source eq "vcard"} {
            $self FetchVCard $jid
        } else {
            $self FetchData $jid $hash
        }
    }

    method HasBytes {hash} {
        expr {[[$client store] module_get [$client account_id] avatar_data $hash] ne ""}
    }

    # ---- the cache: metadata per JID, bytes per hash, both as module state ----
    #
    # Metadata is keyed by the JID exactly as avatars are addressed, which for
    # a room occupant is room@muc/nick; that is why it is module state rather
    # than a PEP item, whose publisher is a bare JID.

    # {hash type bytes width height source} for a JID, or "" when none is cached.
    method Meta {jid} {
        [$client store] module_get_text [$client account_id] avatar_meta $jid
    }

    method PutMeta {jid hash mime bytes width height source {url ""}} {
        set old [lindex [$self CachedRow $jid] 0]
        [$client store] commit [list [$self MetaOp $jid $hash $mime $bytes $width $height $source $url]]
        $self Release $old $hash
    }

    method MetaOp {jid hash mime bytes width height source {url ""}} {
        set meta [dict create hash $hash type $mime bytes $bytes \
            width $width height $height source $source]
        if {$url ne ""} { dict set meta url $url }
        ::tacky::core::storage::op_module_put_text [$client account_id] avatar_meta $jid $meta
    }

    # Bytes and metadata in one group.
    method Cache {jid hash data mime bytes width height source} {
        set old [lindex [$self CachedRow $jid] 0]
        [$client store] commit [list \
            [::tacky::core::storage::op_module_put [$client account_id] avatar_data $hash $data] \
            [$self MetaOp $jid $hash $mime $bytes $width $height $source]]
        $self Release $old $hash
    }

    # A JID moved off $old (to $new, or to nothing): drop the bytes stored
    # under $old unless another JID still names that image.  The walk over
    # every metadata row happens only when a hash changes, which is rare.
    method Release {old {new ""}} {
        if {$old eq "" || $old eq $new} return
        foreach {key value} [[$client store] module_prefix [$client account_id] avatar_meta] {
            set meta [encoding convertfrom utf-8 $value]
            if {[dict exists $meta hash] && [dict get $meta hash] eq $old} return
        }
        [$client store] commit [list \
            [::tacky::core::storage::op_module_delete [$client account_id] avatar_data $old]]
    }

    # Base64 of $b64 decoded, or "" with a log line when it is past MaxBytes;
    # the encoded length is checked first so an oversized payload is never
    # decoded at all.
    method Decode {jid b64} {
        set b64 [string map {\n "" \r "" " " "" \t ""} $b64]
        if {[string length $b64] > ($MaxBytes + 2) / 3 * 4} {
            jlog error "Dropping avatar from '$jid': over the $MaxBytes byte cap"
            return ""
        }
        return [::base64::decode $b64]
    }

    method PutData {hash data} {
        [$client store] commit [list \
            [::tacky::core::storage::op_module_put [$client account_id] avatar_data $hash $data]]
    }

    # The re-ask normally rides a mark, and a reconnect provokes none: the
    # frontend that lived through it has no list to rebuild.  Rows the cache can
    # serve are left alone; whoever marked them has their hash already.
    method OnReady {args} {
        foreach jid [array names VisibleJids] {
            lassign [$self CachedRow $jid] hash source
            if {$hash eq "" || [$self HasBytes $hash]} continue
            $self RefetchMissing $jid $hash $source
        }
        $self ProbeShown
        # Profile styles off: no +notify, so the server tells this device
        # nothing of our own avatar either; it is read once a session.
        if {!$Styles} { catch {$self refresh -jid [$client bare]} }
    }

    method invisible {args} {
        set jid [jid norm [jid noquery [dict get $args -jid]]]
        unset -nocomplain VisibleJids($jid)
    }

    method IsVisible {jid} {
        info exists VisibleJids($jid)
    }

    # XEP-0153: detect vCard avatar hash in presence.
    # Compares to cached hash; triggers FetchVCard only if different.
    # jid: bare JID for rooms, occupant JID (room@muc/nick) for participants.
    # XEP-0084 wins: a JID whose avatar came from PEP ignores the legacy hash.
    method OnVCardPresence {jid stanza} {
        set jid [jid norm $jid]
        if {[$self Ignored $jid]} return
        set xNode [xsearch $stanza x -ns vcard-temp:x:update]
        if {$xNode eq ""} return

        lassign [$self CachedRow $jid] existing source

        # XEP-0153 §3.2: no <photo> is a client not ready to advertise one,
        # which says nothing; an empty <photo/> is no avatar.
        if {[xsearch $stanza x -ns vcard-temp:x:update photo] eq ""} return
        set hash [string trim [xsearch $stanza x -ns vcard-temp:x:update photo -get body]]
        if {$hash eq ""} {
            if {$existing ne "" && $source ne "pubsub"} {
                $self Forget $jid
            }
            return
        }

        if {$existing eq $hash || $source eq "pubsub"} return
        if {[dict getdef $VCardAsked $jid ""] eq $hash} return
        if {[$self IsVisible $jid]} {
            $self FetchVCardFor $jid $hash
        } else {
            dict unset PendingVCardHash $jid
            dict set PendingVCardHash $jid $hash
            if {[dict size $PendingVCardHash] > $MaxPendingVCard} {
                dict unset PendingVCardHash [lindex [dict keys $PendingVCardHash] 0]
            }
        }
    }

    # Ask $jid's vCard for the hash it announced, once per hash a connection.
    method FetchVCardFor {jid hash} {
        # A new hash starts its own retries.
        if {[dict exists $VCardRetry $jid]} {
            catch {tacky::clock after cancel [dict get $VCardRetry $jid token]}
            dict unset VCardRetry $jid
        }
        dict unset VCardAsked $jid
        dict set VCardAsked $jid $hash
        if {[dict size $VCardAsked] > $MaxPendingVCard} {
            dict unset VCardAsked [lindex [dict keys $VCardAsked] 0]
        }
        $self FetchVCard $jid
    }

    # $force 1: asked whatever is on its way (what the entity holds changed
    # since: our own set, a room's 104).
    method FetchVCard {jid {force 0}} {
        if {[$self Ignored $jid]} return
        set want [dict getdef $VCardAsked $jid ""]
        if {!$force && [dict exists $VCardInFlight $jid]} {
            set sent [dict get $VCardInFlight $jid]
            if {$sent eq "" || $sent eq $want} return
        }
        dict set VCardInFlight $jid $want
        $client iq request -to $jid -payload \
            [j vCard -ns vcard-temp] \
            -command [mymethod OnVCardResult $jid]
    }

    # A failed vCard fetch: one that may pass is asked again later (VCardRetry).
    method VCardFailed {jid stanza} {
        set type_ [xsearch $stanza error -get @type]
        set cond [lindex [xsearch $stanza error * -gather tag] 0]
        if {$type_ ne "wait" && $cond ni $VCardPassing} return
        if {![dict exists $VCardAsked $jid]} return
        set tries [expr {[dict exists $VCardRetry $jid] ? [dict get $VCardRetry $jid tries] : 0}]
        if {$tries >= $VCardRetries} {
            # Given up for this connection (kept, so a late failure does not
            # start the count again).
            dict set VCardRetry $jid token ""
            return
        }
        set hash [dict get $VCardAsked $jid]
        set ms [expr {$VCardRetryMs << $tries}]
        dict set VCardRetry $jid [dict create tries [incr tries] \
            token [tacky::clock after $ms [mymethod RetryVCard $jid $hash]]]
    }

    method RetryVCard {jid hash} {
        if {![dict exists $VCardRetry $jid]} return
        dict set VCardRetry $jid token ""
        # Asked only while that hash is still the one wanted.
        if {[dict getdef $VCardAsked $jid ""] ne $hash} {
            dict unset VCardRetry $jid
            return
        }
        $self FetchVCard $jid
    }

    method CancelVCardRetries {} {
        dict for {jid r} $VCardRetry {
            if {[dict get $r token] ne ""} { tacky::clock after cancel [dict get $r token] }
        }
        set VCardRetry [dict create]
    }

    method CachedRow {jid} {
        set meta [$self Meta $jid]
        if {$meta ne ""} {
            return [list [dict get $meta hash] [dict get $meta source]]
        }
        return [list "" ""]
    }

    method OnVCardResult {jid stanza} {
        set sent [dict getdef $VCardInFlight $jid ""]
        dict unset VCardInFlight $jid
        if {[$self Ignored $jid]} return
        set want [dict getdef $VCardAsked $jid ""]
        if {[xsearch $stanza -get @type] eq "error"} {
            # A refusal the room will repeat (no vCard, none served there)
            # is no avatar; a wait or a timeout says nothing.
            if {[xsearch $stanza error -get @type] eq "cancel"
                    && [lindex [xsearch $stanza error * -gather tag] 0] ni $VCardPassing} {
                $self EnsureAnswered $jid 1
            } else {
                dict unset EnsureAsked $jid
            }
            $self VCardFailed $jid $stanza
            return
        }
        $self EnsureAnswered $jid [expr {[xsearch $stanza vCard PHOTO BINVAL -get body] eq ""}]
        if {[dict exists $VCardRetry $jid]} {
            catch {tacky::clock after cancel [dict get $VCardRetry $jid token]}
            dict unset VCardRetry $jid
        }

        if {[lindex [$self CachedRow $jid] 1] eq "pubsub"} return

        # Asked before the hash now wanted was announced: when this is not
        # that photo, it is asked for once more.
        set stale [expr {$want ne "" && $sent ne $want}]
        set base64Data [xsearch $stanza vCard PHOTO BINVAL -get body]
        if {$base64Data eq ""} {
            if {$stale} { $self FetchVCard $jid }
            return
        }

        set type_ [string tolower [string trim [xsearch $stanza vCard PHOTO TYPE -get body]]]
        if {$type_ eq ""} { set type_ "image/png" }
        if {$type_ ni $Mimes} {
            jlog inform "avatar: $jid's vCard photo is $type_, no image type we take"
            return
        }

        set rawData [$self Decode $jid $base64Data]
        if {$rawData eq ""} return
        set hash [::tacky::xmpp::sha1hex $rawData]
        if {$stale && $hash ne $want} { $self FetchVCard $jid }

        set bytes [string length $rawData]
        $self Cache $jid $hash $rawData $type_ $bytes 0 0 vcard

        $client emit avatar <Update> -jid $jid -hash $hash
    }

    # Force a re-fetch from the server, bypassing the hash cache.  Re-requests
    # the PEP metadata node; the result is parsed by the same code as a PEP
    # notification, which then re-fetches the data when the hash differs.
    method refresh {args} {
        set jid [jid norm [jid noquery [dict get $args -jid]]]
        if {[$self Ignored $jid]} {
            set command [dict getdef $args -command ""]
            if {$command ne ""} { {*}$command "" }
            return
        }
        $client iq request -to $jid -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:metadata
            }] -command [mymethod OnRefreshResult $jid [dict getdef $args -command ""] \
                [tacky_onerror $client avatar refresh \
                        [dict getdef $args -command ""] [dict getdef $args -onerror ""]]]
    }

    # A tokened `refresh` hears $command with "" once the metadata is read
    # (the image itself, when it changed, follows as <Changed>), or $onerror
    # with the refusal.
    method OnRefreshResult {jid command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            if {$onerror ne ""} {
                {*}$onerror "Could not refresh the avatar of $jid: [stanza_error_text $stanza]"
            }
            return
        }
        $self ProcessMetadata $jid $stanza
        if {$command ne ""} { {*}$command "" }
    }

    # Fetch the current avatar image from the data node.  We request the
    # latest item rather than the item whose id equals $hash: XEP-0084 says
    # the data item id should be the image SHA-1 (matching the metadata info
    # id), but some servers (e.g. yax.im via mod_vcard_legacy) store the data
    # under a different id, so a by-id request comes back empty.  $hash is
    # still the key we store under, so the metadata->data join stays intact.
    method FetchData {jid hash} {
        if {[$self Ignored $jid]} return
        if {[dict exists $DataAsked [list $jid $hash]]} return
        dict set DataAsked [list $jid $hash] 1
        set meta [$self Meta $jid]
        if {$meta ne "" && [dict get $meta hash] eq $hash
                && [dict exists $meta url] && [dict get $meta url] ne ""} {
            $self FetchUrl $jid $hash [dict get $meta url]
            return
        }
        $client iq request -to $jid -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data -max_items 1
            }] -command [mymethod OnDataResult $jid $hash 0]
    }

    # The newest item is not the image asked for when the node holds more
    # than one rendition (a JPEG published after the PNG): the item under
    # the announced id is asked for once more.
    method FetchDataById {jid hash} {
        if {[$self Ignored $jid]} return
        dict set DataAsked [list $jid $hash] 1
        $client iq request -to $jid -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data { j item -id $hash }
            }] -command [mymethod OnDataResult $jid $hash 1]
    }

    method OnDataResult {jid hash byId stanza} {
        dict unset DataAsked [list $jid $hash]
        if {[$self Ignored $jid]} return
        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "error"} {
            if {$byId} { $self NextRendition $jid $hash }
            return
        }

        set base64Data [xsearch $stanza pubsub items item data -get body]
        if {$base64Data eq ""} {
            if {$byId} { $self NextRendition $jid $hash }
            return
        }

        set rawData [$self Decode $jid $base64Data]
        if {$rawData eq ""} return

        # The bytes are stored under the hash the metadata announced, and one
        # stored copy serves every JID announcing that hash: bytes that are
        # not that image would replace it for all of them. Bytes that are
        # another rendition the metadata lists are that rendition's.
        set got [::tacky::xmpp::sha1hex $rawData]
        if {$got ne $hash} {
            if {!$byId && [$self Alternate $jid $got] ne ""} {
                $self TakeRendition $jid $got $rawData
                return
            }
            if {!$byId} {
                $self FetchDataById $jid $hash
                return
            }
            jlog error "Dropping avatar data from '$jid': not the image $hash" \
                -stanza $stanza
            $self NextRendition $jid $hash
            return
        }

        if {[$self Alternate $jid $hash] ne ""} {
            $self TakeRendition $jid $hash $rawData
            return
        }
        $self PutData $hash $rawData

        $client emit avatar <Update> -jid $jid -hash $hash
    }

    # The data node does not hold rendition $hash of $jid's avatar (item
    # not found, or an answer without it): the next rendition the metadata
    # lists, by its id, until none is left (an ejabberd PEP node keeping
    # one item may hold the JPEG and not the PNG the metadata names).
    method NextRendition {jid hash} {
        set others [dict getdef $Alternates $jid {}]
        set at [lsearch -exact [lmap a $others { dict get $a hash }] $hash]
        set next [lindex $others [expr {$at + 1}]]
        if {$next eq ""} return
        set h [dict get $next hash]
        if {[$self HasBytes $h]} {
            $self TakeRendition $jid $h ""
            return
        }
        jlog inform "avatar: $jid's data node lacks $hash; trying its [dict get $next type] rendition"
        $self FetchDataById $jid $h
    }

    # Rendition $hash of $jid's current metadata, its bytes $rawData ("" when
    # they are stored already), becomes $jid's avatar.
    method TakeRendition {jid hash rawData} {
        if {[$self Ignored $jid]} return
        set a [$self Alternate $jid $hash]
        if {$a eq ""} return
        if {$rawData ne ""} { $self PutData $hash $rawData }
        $self PutMeta $jid $hash [dict get $a type] [dict get $a bytes] \
            [dict get $a width] [dict get $a height] pubsub
        $client emit avatar <Update> -jid $jid -hash $hash
    }

    # A rendition published by url (XEP-0084 §4.2.1), fetched as every
    # automatic download is, its owner the sender (http.tcl -auto: https, a
    # contact's under the default policy, and the account's domain unless
    # attachment_autofetch_foreign says any host, and then to the public
    # internet only: no address of this device or the LAN), at
    # most MaxBytes, and kept only when its SHA-1 is the announced id.
    #
    # At most MaxUrlFetches at once per account, the rest queued in order
    # (a first roster of 200 contacts behind a gateway that publishes its
    # avatars by url would ask for all of them at once, and a limiter in
    # front of the gateway refuse the most). A url
    # that gives no image (an error, a status that is not 2xx, other bytes)
    # is followed by one try of the data node by the info's id
    # (UrlFallback): a publisher may hold the bytes there as well.
    variable UrlSeq 0
    typevariable MaxUrlFetches 4
    # The url fetches on their way (download id -> 1), and those waiting
    # for a place, as {jid hash url} in order. The queue is the session's
    # (a reconnect's metadata asks again); what is on its way runs out.
    variable UrlRunning {}
    variable UrlQueue {}
    method FetchUrl {jid hash url} {
        if {[$self Ignored $jid]} return
        # A peer's url: never in the clear, not even to "this machine".
        if {![string match -nocase https://* $url]} {
            $self OnUrlError $jid $url "not an https URL" $hash
            return
        }
        if {[dict size $UrlRunning] >= $MaxUrlFetches} {
            lappend UrlQueue [list $jid $hash $url]
            return
        }
        set id avatar-[incr UrlSeq]-$hash
        dict set UrlRunning $id 1
        set acc [$client AccountKey]
        if {[catch {
            [$client cget -owner] http download -id $id \
                -url $url -acc $acc -auto 1 -from [jid bare $jid] -max_bytes $MaxBytes \
                -command [mymethod OnUrlResult $id $jid $hash $url] \
                -onerror [mymethod OnUrlErrorFor $id $jid $hash $url]
        } err]} {
            $self UrlDone $id
            $self OnUrlError $jid $url $err $hash
        }
    }

    # Url fetch $id ended: its place goes to the next one waiting. One
    # drain at a time: a fetch refused at once ends inside FetchUrl and
    # comes back here, which would start the next one inside it, so a
    # queue of a few hundred refusals (a roster of gateway contacts whose
    # links a host refuses) would go as deep as Tcl's recursion limit and
    # leave entries running for ever; a fetch ending
    # while the drain runs leaves its place to that loop.
    variable UrlDraining 0
    method UrlDone {id} {
        dict unset UrlRunning $id
        if {$UrlDraining} return
        set UrlDraining 1
        try {
            while {[llength $UrlQueue] && [dict size $UrlRunning] < $MaxUrlFetches} {
                set next [lindex $UrlQueue 0]
                set UrlQueue [lrange $UrlQueue 1 end]
                $self FetchUrl {*}$next
            }
        } finally {
            set UrlDraining 0
        }
    }

    method OnUrlError {jid url why {hash ""}} {
        dict unset DataAsked [list $jid $hash]
        jlog inform "avatar: not fetching $jid's avatar from [log_url $url]: [log_redact $why]"
        if {$hash ne ""} { $self UrlFallback $jid $hash }
    }

    # The url gave no image: the data node is asked once for the item
    # under the announced id, as XEP-0084 publishes it beside any url.
    # Its answer is OnDataResult's (a different image is dropped).
    method UrlFallback {jid hash} {
        if {[dict exists $DataAsked [list $jid $hash]]} return
        $self FetchDataById $jid $hash
    }

    method OnUrlErrorFor {id jid hash url why} {
        $self UrlDone $id
        $self OnUrlError $jid $url $why $hash
    }

    method OnUrlResult {id jid hash url result} {
        $self UrlDone $id
        dict unset DataAsked [list $jid $hash]
        if {[$self Ignored $jid]} return
        set status [dict get $result status]
        if {$status < 200 || $status >= 300} {
            $self OnUrlError $jid $url "HTTP $status" $hash
            return
        }
        set rawData [dict get $result data]
        if {[::tacky::xmpp::sha1hex $rawData] ne $hash} {
            jlog error "Dropping avatar from '$jid' at [log_url $url]: not the image $hash"
            $self UrlFallback $jid $hash
            return
        }
        $self PutData $hash $rawData
        $client emit avatar <Update> -jid $jid -hash $hash
    }

}
