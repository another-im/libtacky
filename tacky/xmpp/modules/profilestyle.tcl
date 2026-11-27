package require sha1

if 0 {
    tacky_profilestyle - the look a person gives their profile
    (https://ns.another.im/profile-style/0,
    docs/protocol/profile-style-0.md): a wallpaper and an accent colour,
    beside the avatar and the cover. No XEP has one. The style is one PEP
    item; its wallpaper is published as XEP-0084 publishes an avatar (the
    bytes in a data node under their SHA-1, the style naming them), so the
    style item itself stays small.

    The account's accent and background live sealed among the user's own
    devices (chatstyle-0.md, the account's default). This node is only
    their optional public copy: the host publishes it when the account's
    `publish` flag is on and withdraws it when the flag goes off; libtacky
    never publishes it by itself.

    The owner picks who reads it: everyone (access model open) or, deprecated
    and still read, only the account's own devices (whitelist). Going private first
    publishes an empty style where contacts can still read it, so the copies
    they keep are dropped.

    Ours and everyone else's are kept as covers are (cover.tcl): the style
    per JID (module state profilestyle_meta), the wallpaper's bytes per
    SHA-1 (profilestyle_data), fetched while the host shows the JID
    (`visible`), our own always.

    Tacky API:
        tacky profilestyle get -acc $acc -jid $jid
            {accent access background wallpaper {hash type bytes width height}},
            {} when none is known
        tacky profilestyle wallpaper -acc $acc -hash $hash
            The wallpaper bytes stored under a hash ("" when none)
        tacky profilestyle publish -acc $acc ?-accent #rgb|auto|""?
                ?-access public|private? ?-background pattern|plain|image|none|""?
                ?-wallpaper $bytes|""? ?-type $mime? ?-width $w? ?-height $h?
                ?-command $cb? ?-onerror $ecb?
            Publish our style; what is not given stays as it was. A
            wallpaper taken away takes its data node with it
        tacky profilestyle clear -acc $acc ?-command $cb? ?-onerror $ecb?
            Publish an empty style (the defaults) and drop our local copy
        tacky profilestyle withdraw -acc $acc ?-command $cb? ?-onerror $ecb?
            Empty a public style (contacts drop theirs) by a publish
            without publish-options, so the node keeps its access model; a
            private one is not emptied. Then delete the wallpaper's data
            node and the style node; nothing is left
        tacky profilestyle refresh -acc $acc -jid $jid ?-command $cb? ?-onerror $ecb?
            Read a JID's style node again; for our own JID, whether our
            style is still on the server (`get` answers {} when it is not)
        tacky profilestyle visible -acc $acc -jid $jid
        tacky profilestyle invisible -acc $acc -jid $jid

    Events:
        tacky listen profilestyle <Update> -acc ... -jid <bare-jid>
        tacky listen profilestyle <Failed> -acc ... -jid <our-bare-jid>
                -op publish|withdraw -condition <cond> -error <text>
}

tacky::type tacky_profilestyle {

    typevariable NODE https://ns.another.im/profile-style/0
    typevariable DATA_NODE https://ns.another.im/profile-style/0#wallpaper
    typevariable ITEM current

    # The largest wallpaper we publish: 128 KiB, its data item's stanza
    # (base64, a third larger) well under the 256 KiB both ejabberd and
    # Prosody take by default. A larger one is refused before the wire.
    typevariable PublishMaxBytes 131072
    # The largest wallpaper kept for anyone else.
    typevariable MaxBytes 1048576

    variable client
    variable VisibleJids {}
    variable Parked {}
    variable DataAsked {}

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NODE -contacts [mymethod OnNotification]
        $client caps addFeature $NODE+notify
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self <Ready> [mymethod OnReady]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler $NODE}
    }

    method OnDisconnect {args} {
        set Parked {}
        set DataAsked {}
    }

    method OnReady {args} {
        set jids [dict keys $VisibleJids]
        lappend jids [$self Own]
        foreach jid [lsort -unique $jids] {
            set hash [$self WallpaperHash $jid]
            if {$hash ne "" && ![$self HasBytes $hash]} { $self FetchData $jid $hash }
        }
    }

    method Own {} {
        jid norm [jid bare [$client cget -jid]]
    }

    # ---- what the host asks ----

    tackymethod get {args} {
        set jid [jid norm [jid noquery [dict get $args -jid]]]
        set meta [$self Meta $jid]
        if {$meta eq ""} { return {} }
        set out {}
        foreach k {accent access background} {
            if {[dict getdef $meta $k ""] ne ""} { dict set out $k [dict get $meta $k] }
        }
        set w [dict getdef $meta wallpaper ""]
        if {$w ne ""} {
            dict set out wallpaper $w
            # A wallpaper with no background word (an older publisher's): image.
            if {![dict exists $out background]} { dict set out background image }
        }
        return $out
    }

    tackymethod wallpaper {args} {
        [$client store] module_get [$client account_id] profilestyle_data [dict get $args -hash]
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
        if {[$self Meta $jid] eq ""} return
        set hash [$self WallpaperHash $jid]
        if {$hash eq "" || [$self HasBytes $hash]} {
            $client emit profilestyle <Update> -jid $jid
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

    # ---- checks shared by the writer and the reader ----

    # A colour as #rgb or #rrggbb, lower-case; "" for anything else.
    proc Colour {v} {
        set v [string tolower [string trim $v]]
        expr {[regexp {^#([0-9a-f]{3}|[0-9a-f]{6})$} $v] ? $v : ""}
    }

    proc Accent {v} {
        set v [string tolower [string trim $v]]
        expr {$v eq "auto" ? "auto" : [Colour $v]}
    }

    # The image types taken for a picture, lower-case, parameters refused:
    # PNG, JPEG, WebP and GIF, which every host draws as an image. Anything
    # else (image/svg+xml, which can carry script) is "".
    proc ImageType {v} {
        set v [string tolower [string trim $v]]
        expr {$v in {image/png image/jpeg image/webp image/gif} ? $v : ""}
    }

    # ---- our own style ----

    method publish {args} {
        $client RefuseAnonymous "publish a profile style"
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client profilestyle publish $command [dict getdef $args -onerror ""]]
        set cur [$self Meta [$self Own]]
        set old [dict create accent "" access "" background "" wallpaper ""]
        if {$cur ne ""} { set old [dict merge $old $cur] }
        set new $old
        if {[dict exists $args -accent]} {
            set v [dict get $args -accent]
            set ok [Accent $v]
            if {$v ne "" && $ok eq ""} {
                return -code error -errorcode {TACKY PROFILESTYLE COLOUR} \
                    "profilestyle publish: -accent must be a colour like #c9a0dc or auto, not \"$v\""
            }
            dict set new accent $ok
        }
        if {[dict exists $args -access]} {
            set v [dict get $args -access]
            if {$v ni {public private}} {
                return -code error -errorcode {TACKY PROFILESTYLE ACCESS} \
                    "profilestyle publish: -access must be public or private, not \"$v\""
            }
            dict set new access $v
        }
        if {[dict get $new access] eq ""} { dict set new access public }
        if {[dict exists $args -background]} {
            set v [string trim [dict get $args -background]]
            if {$v ni {"" pattern plain image none}} {
                return -code error -errorcode {TACKY PROFILESTYLE BACKGROUND} \
                    "profilestyle publish: -background must be pattern, plain, image or none, not \"$v\""
            }
            dict set new background $v
        }
        set bytes ""
        if {[dict exists $args -wallpaper]} {
            set data [dict get $args -wallpaper]
            if {$data eq ""} {
                dict set new wallpaper ""
            } else {
                set given [dict getdef $args -type image/jpeg]
                set mime [ImageType $given]
                if {$mime eq ""} {
                    return -code error -errorcode {TACKY PROFILESTYLE TYPE} \
                        "profilestyle publish: -type must be image/png, image/jpeg, image/webp or image/gif, not \"$given\""
                }
                set size [string length $data]
                if {$size > $PublishMaxBytes} {
                    jlog warn "profilestyle publish: a $mime of $size bytes refused, over the $PublishMaxBytes-byte cap"
                    return -code error -errorcode {TACKY PROFILESTYLE TOO_LARGE} \
                        "profilestyle publish: the wallpaper is $size bytes, over the\
                        [expr {$PublishMaxBytes / 1024}] KiB it may have; scale or compress it first"
                }
                set w [dict create hash [::sha1::sha1 -hex $data] type $mime bytes $size]
                foreach k {width height} {
                    set v [dict getdef $args -$k ""]
                    if {$v eq ""} continue
                    if {![regexp {^[0-9]{1,9}$} $v]} {
                        error "profilestyle publish: -$k must be a size in pixels, not \"$v\""
                    }
                    dict set w $k $v
                }
                dict set new wallpaper $w
                set bytes $data
            }
        }
        # The background image goes with a wallpaper only; a wallpaper
        # taken away takes an image background with it.
        if {[dict get $new background] eq "image" && [dict get $new wallpaper] eq ""} {
            if {[dict exists $args -background]} {
                return -code error -errorcode {TACKY PROFILESTYLE BACKGROUND} \
                    "profilestyle publish: -background image needs a wallpaper"
            }
            dict set new background ""
        }
        # The wallpaper's bytes go up again when they are new, and when the
        # access changed: the data node is reconfigured by that publish.
        set access [dict get $new access]
        set w [dict get $new wallpaper]
        if {$w ne "" && $bytes eq "" && $access ne [dict get $old access]} {
            set bytes [$self wallpaper -hash [dict get $w hash]]
        }
        set steps {}
        # Private after public: an empty style first, where contacts still
        # read it, so the copies they hold go.
        if {$access eq "private" && [dict get $old access] eq "public"} {
            lappend steps [list style [dict create accent "" access "" background "" wallpaper ""] public]
        }
        if {$bytes ne ""} { lappend steps [list data $w $bytes $access] }
        lappend steps [list style $new $access]
        # A wallpaper taken away: its bytes go from the data node too, once
        # the style no longer names them.
        if {$w eq "" && [dict get $old wallpaper] ne ""} { lappend steps [list drop] }
        $self Step $steps [list $new $bytes] $command $onerror
        return
    }

    method Step {steps done command onerror {stanza ""}} {
        if {$stanza ne "" && [xsearch $stanza -get @type] eq "error"} {
            $self Failed publish $stanza "Profile style publish failed" $onerror
            return
        }
        if {![llength $steps]} {
            lassign $done new bytes
            set own [$self Own]
            set w [dict get $new wallpaper]
            set ops {}
            if {$bytes ne ""} {
                lappend ops [::tacky::core::storage::op_module_put [$client account_id] \
                    profilestyle_data [dict get $w hash] $bytes]
            }
            $self PutMeta $own $new $ops
            $client emit profilestyle <Update> -jid $own
            Answer $command ""
            return
        }
        set rest [lrange $steps 1 end]
        set step [lindex $steps 0]
        set next [mymethod Step $rest $done $command $onerror]
        switch -- [lindex $step 0] {
            data {
                lassign $step - w bytes access
                set item [j item -id [dict get $w hash] {
                    j data -ns $::tacky_profilestyle::DATA_NODE \
                        -body [binary encode base64 -maxlen 0 $bytes]
                }]
                $self Send $DATA_NODE $item $access $next
            }
            style {
                lassign $step - style access
                $self Send $NODE [j item -id $ITEM { j #as-is [::tacky_profilestyle::StyleXml $style] }] \
                    $access $next
            }
            drop {
                $client iq request -type set -payload \
                    [j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                        j delete -node $::tacky_profilestyle::DATA_NODE
                    }] -command [list apply {{next stanza} {
                        # item-not-found: no node, as wanted.
                        if {[xsearch $stanza -get @type] eq "error"
                                && [dict get [stanza_error $stanza] condition] eq "item-not-found"} {
                            set stanza ""
                        }
                        {*}$next $stanza
                    }} $next]
            }
        }
    }

    # A publish or withdraw refused (or cut off): -onerror hears it in
    # words, and <Failed> tells it to whoever listens.
    method Failed {op stanza fallback onerror} {
        set text [ErrorText $stanza $fallback]
        set cond [dict get [stanza_error $stanza] condition]
        jlog warn "profilestyle $op: $text"
        $client emit profilestyle <Failed> -jid [$self Own] -op $op -condition $cond -error $text
        Answer $onerror $text
    }

    method Send {node item access next} {
        if {$access eq "private"} {
            $client pubsub publishPrivate $node $item \
                {pubsub#access_model whitelist pubsub#persist_items true} $next
        } else {
            $client pubsub publishItem $node $item {pubsub#access_model open} $next
        }
    }

    proc StyleXml {style} {
        set attrs {}
        foreach k {accent access background} {
            if {[dict getdef $style $k ""] ne ""} { lappend attrs -$k [dict get $style $k] }
        }
        set w [dict get $style wallpaper]
        j style -ns $::tacky_profilestyle::NODE {*}$attrs {
            if {$w ne ""} {
                set wa [list -id [dict get $w hash] -bytes [dict get $w bytes] -type [dict get $w type]]
                foreach k {width height} {
                    if {[dict getdef $w $k ""] ne ""} { lappend wa -$k [dict get $w $k] }
                }
                j wallpaper {*}$wa
            }
        }
    }

    method clear {args} {
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client profilestyle clear $command [dict getdef $args -onerror ""]]
        set cur [$self Meta [$self Own]]
        set access [expr {$cur ne "" && [dict getdef $cur access ""] eq "private" ? "private" : "public"}]
        set empty [dict create accent "" access "" background "" wallpaper ""]
        $self Send $NODE [j item -id $ITEM { j #as-is [::tacky_profilestyle::StyleXml $empty] }] \
            $access [mymethod OnCleared $command $onerror]
        return
    }

    method OnCleared {command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            Answer $onerror [ErrorText $stanza "Profile style removal failed"]
            return
        }
        $self Forget [$self Own]
        Answer $command ""
    }

    # withdraw: the copy gone from the server, the node's access model
    # never widened for it. A public style (or one not known here) is
    # first emptied, so whoever was told of the old one drops it, by a
    # publish without publish-options: the node keeps the access model it
    # has (a whitelist one stays whitelist; no precondition, so no
    # reconfigure), and one that is not there is made at the server's
    # default and deleted next. A private style only our own devices read:
    # nothing to empty. Then the wallpaper's data node and the style node
    # go (XEP-0060 owner delete on our own PEP service, which a whitelist
    # node takes as it is; item-not-found is no node, fine). Our local copy
    # is forgotten; <Update> for our own JID.
    method withdraw {args} {
        $client RefuseAnonymous "withdraw a profile style"
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client profilestyle withdraw $command [dict getdef $args -onerror ""]]
        set nodes [list $DATA_NODE $NODE]
        set cur [$self Meta [$self Own]]
        if {$cur ne "" && [dict getdef $cur access ""] eq "private"} {
            $self Withdrawn deleted $nodes $command $onerror
            return
        }
        set empty [dict create accent "" access "" background "" wallpaper ""]
        $client pubsub publishItem $NODE \
            [j item -id $ITEM { j #as-is [::tacky_profilestyle::StyleXml $empty] }] {} \
            [mymethod Withdrawn emptied $nodes $command $onerror]
        return
    }

    method Withdrawn {what nodes command onerror {stanza ""}} {
        if {$stanza ne "" && [xsearch $stanza -get @type] eq "error"} {
            set cond [dict get [stanza_error $stanza] condition]
            # precondition-not-met to the empty publish: a node configured
            # otherwise than the server's default, never reconfigured for
            # this; the deletes take it all the same.
            if {$what eq "emptied"} {
                set fine [llength [xsearch $stanza error precondition-not-met \
                    -ns http://jabber.org/protocol/pubsub#errors]]
            } else {
                set fine [expr {$cond eq "item-not-found"}]
            }
            if {!$fine} {
                $self Failed withdraw $stanza "Profile style withdrawal failed" $onerror
                return
            }
        }
        if {![llength $nodes]} {
            set own [$self Own]
            if {[$self Meta $own] eq ""} {
                $client emit profilestyle <Update> -jid $own
            } else {
                $self Forget $own
            }
            Answer $command ""
            return
        }
        set node [lindex $nodes 0]
        $client iq request -type set -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub#owner { j delete -node $node }] \
            -command [mymethod Withdrawn deleted [lrange $nodes 1 end] $command $onerror]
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

    # ---- everyone's styles ----

    method refresh {args} {
        set jid [jid norm [jid noquery [dict get $args -jid]]]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client profilestyle refresh $command [dict getdef $args -onerror ""]]
        $client iq request -to $jid -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $::tacky_profilestyle::NODE -max_items 1
            }] -command [mymethod OnRefreshResult $jid $command $onerror]
        return
    }

    # item-not-found: no style. forbidden, not-authorized or not-allowed
    # (ejabberd's closed node): a private one, not ours to read -- also
    # none. Any other refusal changes nothing.
    method OnRefreshResult {jid command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            set cond [dict get [stanza_error $stanza] condition]
            if {$cond in {item-not-found forbidden not-authorized not-allowed}} {
                $self Forget $jid
                Answer $command ""
                return
            }
            Answer $onerror [ErrorText $stanza "Could not read the profile style of $jid"]
            return
        }
        set style [lindex [xsearch $stanza pubsub items item style -ns $NODE] 0]
        if {$style eq ""} {
            $self Forget $jid
        } else {
            $self TakeStyle $jid $style
        }
        Answer $command ""
    }

    method OnNotification {stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        if {[llength [xsearch $stanza event delete]] || [llength [xsearch $stanza event purge]]} {
            $self Forget $from
            return
        }
        if {[llength [xsearch $stanza event items retract]]} {
            $self Forget $from
            return
        }
        set style [lindex [xsearch $stanza event items item style -ns $NODE] 0]
        if {$style eq ""} return
        $self TakeStyle $from $style
    }

    # A <style/>: each attribute out of its set is left out; an empty one
    # (no look of its own) is no style.
    method TakeStyle {jid el} {
        lassign [xsearch $el -get {@accent @access @background}] accent access background
        set accent [Accent $accent]
        if {$access ni {public private}} { set access "" }
        if {$background ni {pattern plain image none}} { set background "" }
        # The access word is the owner's note to its own devices.
        if {$jid ne [$self Own]} { set access "" }
        set w ""
        foreach info [xsearch $el wallpaper] {
            lassign [xsearch $info -get {@id @type @bytes @width @height @url}] \
                hash mime bytes width height url
            set hash [string tolower $hash]
            if {$url ne "" || ![regexp {^[0-9a-f]{40}$} $hash]} continue
            foreach v {bytes width height} {
                if {![regexp {^[0-9]{1,9}$} [set $v]]} { set $v "" }
            }
            if {$bytes ne "" && $bytes > $MaxBytes} continue
            set mime [ImageType $mime]
            set w [dict create hash $hash type $mime bytes $bytes]
            if {$width ne ""} { dict set w width $width }
            if {$height ne ""} { dict set w height $height }
            break
        }
        # image only with a wallpaper; a wallpaper alone (an older
        # publisher's) is an image background.
        if {$background eq "image" && $w eq ""} { set background "" }
        if {$background eq "" && $w ne ""} { set background image }
        # Ours keeps its access word even with nothing else: the next
        # publish keeps the node where it is.
        if {$accent eq "" && $w eq "" && $access eq "" && $background eq ""} {
            $self Forget $jid
            return
        }
        $self PutMeta $jid [dict create accent $accent access $access background $background wallpaper $w]
        if {$w eq ""} {
            dict unset Parked $jid
            $client emit profilestyle <Update> -jid $jid
            return
        }
        set hash [dict get $w hash]
        if {[$self HasBytes $hash]} {
            dict unset Parked $jid
            $client emit profilestyle <Update> -jid $jid
        } elseif {[$self IsVisible $jid]} {
            # The look now, the picture when it is in.
            $client emit profilestyle <Update> -jid $jid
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
                j items -node $::tacky_profilestyle::DATA_NODE { j item -id $hash }
            }] -command [mymethod OnDataResult $jid $hash]
    }

    method OnDataResult {jid hash stanza} {
        dict unset DataAsked [list $jid $hash]
        if {[xsearch $stanza -get @type] eq "error"} return
        set b64 [xsearch $stanza pubsub items item data -ns $DATA_NODE -get body]
        if {$b64 eq ""} return
        set b64 [string map {\n "" \r "" " " "" \t ""} $b64]
        if {[string length $b64] > ($MaxBytes + 2) / 3 * 4} {
            jlog error "Dropping $jid's wallpaper: over the $MaxBytes byte cap"
            return
        }
        if {[catch {binary decode base64 -strict $b64} data] || $data eq ""} {
            jlog error "Dropping $jid's wallpaper: not base64"
            return
        }
        if {[::sha1::sha1 -hex $data] ne $hash} {
            jlog error "Dropping $jid's wallpaper: not the image $hash"
            return
        }
        if {[$self WallpaperHash $jid] ne $hash} return
        [$client store] commit [list \
            [::tacky::core::storage::op_module_put [$client account_id] profilestyle_data $hash $data]]
        $client emit profilestyle <Update> -jid $jid
    }

    # ---- the cache ----

    method Meta {jid} {
        [$client store] module_get_text [$client account_id] profilestyle_meta $jid
    }

    method WallpaperHash {jid} {
        set meta [$self Meta $jid]
        if {$meta eq ""} { return "" }
        set w [dict getdef $meta wallpaper ""]
        expr {$w eq "" ? "" : [dict get $w hash]}
    }

    method HasBytes {hash} {
        expr {[[$client store] module_get [$client account_id] profilestyle_data $hash] ne ""}
    }

    method PutMeta {jid meta {ops {}}} {
        set old [$self WallpaperHash $jid]
        lappend ops [::tacky::core::storage::op_module_put_text [$client account_id] \
            profilestyle_meta $jid $meta]
        [$client store] commit $ops
        set w [dict get $meta wallpaper]
        $self Release $old [expr {$w eq "" ? "" : [dict get $w hash]}]
    }

    method Forget {jid} {
        dict unset Parked $jid
        set old [$self WallpaperHash $jid]
        if {[$self Meta $jid] eq ""} return
        [$client store] commit [list \
            [::tacky::core::storage::op_module_delete [$client account_id] profilestyle_meta $jid]]
        $self Release $old
        $client emit profilestyle <Update> -jid $jid
    }

    method Release {old {new ""}} {
        if {$old eq "" || $old eq $new} return
        foreach {key value} [[$client store] module_prefix [$client account_id] profilestyle_meta] {
            set meta [encoding convertfrom utf-8 $value]
            set w [expr {[dict exists $meta wallpaper] ? [dict get $meta wallpaper] : ""}]
            if {$w ne "" && [dict get $w hash] eq $old} return
        }
        [$client store] commit [list \
            [::tacky::core::storage::op_module_delete [$client account_id] profilestyle_data $old]]
    }
}
