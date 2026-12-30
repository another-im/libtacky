if 0 {
    tacky_omemo_publish - our own device list and bundles put up: the OMEMO
    module's part `publish`.

    A bundle is read before it is written, and goes up only when it differs
    (PublishBundle); the list that names this device waits until the
    bundles are up (ListHeld, ReleaseOwnList), since a peer that reads the
    list asks for them, or goes right behind them on the stream where the
    server will not refuse them (ListsBehindBundles). After key exchanges
    spent pre-keys the bundles go up again, seldom, sooner when many went
    (SchedulePublishBundle). Our devices found gone are taken off a list
    together (PruneOwnDevice).

    The host is told when others can write to this device (NoteListed).

    The checks it keeps: nothing is encrypted while a list that is to name
    us waits (RequireOwnListed); what a wipe takes off, and this device once
    retired, is on no list this builds (PublishDevicelist); a list that
    changed while ours was out is read again, not taken as ours
    (OnDevicelistPublished).

    `still` and `down` at the connection's end; the prunes go with
    CancelPrunes, the retired mark with the next <Ready>.
}

tacky::type tacky_omemo_publish {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
    }

    destructor {
        tacky::clock after cancel $FirstTimer
        tacky::clock after cancel $RepublishToken
        tacky::clock after cancel $OwnPruneToken
        tacky::clock after cancel $ParkedTimer
        dict for {p timer} $AnswerTimers { tacky::clock after cancel $timer }
    }

    # Whether our :2 list was republished this connection to put our label
    # right (ApplyDevicelist): once, so a server that drops the attribute does
    # not have us republish at every +notify.
    variable LabelFixed 0

    # The timer of the next bundle republish, and the forgetting of the
    # previous signed pre-key (armed at a connect).
    variable RepublishToken ""

    # When the armed republish runs (clock-ms), when the last one ran, and
    # how many pre-keys key exchanges spent since it (SchedulePublishBundle).
    variable RepublishAt 0
    variable LastRefill 0
    variable SpentSince 0

    # profile -> our devices taken off that list this connection, and the
    # `after idle` of the publish.
    variable OwnPruned {}
    variable OwnPruneToken ""
    # Whether this device took itself off our lists, until the next <Ready>:
    # 1 its lists alone (retireDevice), 2 its bundles too (retire).
    variable Retired 0
    # Profile -> whether a list publish waits for our bundle under it (1, or
    # `label` for a list to republish under our label alone), which
    # is checked and published first at a connect (PublishBundle holdList):
    # peers told of the device by the list fetch the bundle at once. Every
    # held list waits for every held profile's bundle (BundlesUp, the
    # profiles whose bundle is up): a peer speaking both, told of the device
    # by one list, fetches the other profile's bundle too, and one fetched
    # before ours is up left it holding a key that was not this device's
    # (MongooseIM, where our :2 bundle's publish takes a configure and two
    # publishes).
    variable ListHeld {}
    variable BundlesUp {}

    # Whether a device made on this connection is not on our lists yet, and
    # the timer of FIRST_LIST_HOLD_MS (FirstListing).
    variable First 0
    variable FirstTimer ""

    # Profile -> 1: the server said on this connection that it has a bundle
    # of this device's identity; and {device profiles} as <Listed> last told
    # it, "" before the first on a connection (TellListed).
    variable BundleThere {}
    variable ListedTold ""

    # Wipes of our own identities (WipeOwn): whether one runs, profile -> the
    # ids it takes off that list (PublishDevicelist leaves them out
    # meanwhile), and the readings of our publications in flight
    # (TakeInventory).
    variable Wiping 0
    variable Wiped {}

    # No device of ours waits to be taken off a list.
    method CancelPrunes {} {
        set OwnPruned [dict create]
        tacky::clock after cancel $OwnPruneToken
        set OwnPruneToken ""
    }

    # The held pre-keys near the store's cap are mostly on our published
    # bundles (SPENT_FULL_UNPUB): put them up again now, so that those
    # leave Unpub and the room SpentRoom makes is theirs, not a key another
    # sender may have drawn. At most once in SPENT_FULL_REPUBLISH_MS.
    method RepublishNow {n} {
        set now [tacky::clock milliseconds]
        if {$LastRefill != 0 && $now - $LastRefill < $::xmpp::client::omemo::SPENT_FULL_REPUBLISH_MS} return
        if {$RepublishToken ne "" && $RepublishAt <= $now} return
        if {$RepublishToken ne ""} { tacky::clock after cancel $RepublishToken }
        jlog debug "OMEMO $n spent pre-keys still on our bundles, near the store's cap: up again now"
        set RepublishAt $now
        set RepublishToken [tacky::clock after idle [mymethod FlushPublishBundle]]
    }

    # <Listed>, when what it says changed: the profiles under which others
    # can write to this device, our list naming it and its bundle being there
    # both by the server's word (an answer, an ack, a +notify), never by what
    # we sent. The first on a connection waits until there is one.
    method NoteListed {} {
        if {![$omemo IdentityLoaded]} return
        set now [$self ListedNow]
        if {$now eq $ListedTold || ($ListedTold eq "" && ![llength [lindex $now 1]])} return
        $self TellListed
    }
    method TellListed {} {
        set ListedTold [$self ListedNow]
        lassign $ListedTold device profiles
        $client emit omemo <Listed> -device $device -profiles $profiles
    }
    method ListedNow {} {
        set own [$omemo DeviceId]
        list $own [lmap p $::xmpp::client::omemo::PROFILES {
            if {![dict exists $BundleThere $p] || $own ni [$omemo ListOf [$omemo AccountJid] $p]} continue
            set p
        }]
    }

    # Whether the server has a bundle of ours under $p, by its word.
    method BundleIs {p there} {
        if {$there} { dict set BundleThere $p 1 } else { dict unset BundleThere $p }
        $self NoteListed
    }

    # This device put on our $p list when it is missing there, taken off
    # when it is retired, its label mended.
    method OwnListRight {p devices} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {$Retired == 2 && $Device in $devices} { $omemo RetireLook $p }
        if {$Device ni $devices && !$Retired} {
            if {[dict exists $ListHeld $p]} {
                # ReleaseOwnList publishes it once our bundle is up.
                dict set ListHeld $p 1
            } elseif {[lsort -integer [linsert $devices end $Device]] in [$omemo OwnFlying $p]} {
                # The list our publish on its way was built from, heard once
                # more: what a server tells at our presence crosses it. If
                # it was written after ours all the same, the publish's
                # answer has it read again, and this device put back.
                return
            } elseif {[$self ListFull $p $devices]} {
                return
            } else {
                $self PublishDevicelist $p [linsert $devices end $Device]
            }
        } elseif {$p eq "v2" && !$Retired && !$LabelFixed
                && [dict getdef [$omemo LabelsOf $accountJid] $Device label ""]
                    ne [$self OwnLabel]} {
            # Listed, but not under our label (renamed while offline, or a
            # list another client rewrote); a list held goes out with it
            # once released.
            set LabelFixed 1
            if {![dict exists $ListHeld $p]} {
                $self PublishDevicelist $p $devices
            } elseif {[dict get $ListHeld $p] eq "0"} {
                dict set ListHeld $p label
            }
        }
    }

    # Whether our $p list names as many devices as are read of it: this one
    # may be past them, and would be put on it again without end.
    method ListFull {p devices} {
        if {[llength $devices] < $::xmpp::client::omemo::MAX_OWN_LIST_DEVICES} { return 0 }
        jlog warn "OMEMO own $p device list is full ([llength $devices] devices):\
            this device is not put on it"
        return 1
    }

    # Take this device off our published lists, for a session whose identity
    # dies with it (a transient front end, a test rig): left behind, every
    # peer would fetch a bundle for it and encrypt to it for good. The bundles
    # stay: an unlisted bundle costs a peer nothing. Retired, the device stays
    # off until the next <Ready>: a held list goes out without it
    # (ReleaseOwnList) and our list's +notify does not put it back
    # (ApplyDevicelist).
    method retireDevice {} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {![$omemo IdentityLoaded] || $accountJid eq "" || $Retired} return
        set Retired 1
        set own $Device
        foreach p $::xmpp::client::omemo::PROFILES {
            set key [list $accountJid $p]
            if {![$omemo ListKnown {*}$key]} continue
            set devices [lsearch -all -inline -not -exact [$omemo ListOf {*}$key] $own]
            if {$devices eq [$omemo ListOf {*}$key]} continue
            $self PublishDevicelist $p $devices
        }
    }

    method PublishDevicelist {p devices} {
        set Device [$omemo DeviceId]
        # What a wipe in flight takes off stays off, whatever list this was
        # built from, and so does this device once retired.
        set devices [lmap d $devices {
            if {$d in [dict getdef $Wiped $p {}] || ($Retired && $d == $Device)} continue
            set d
        }]
        set labels [expr {[prof $p labels] ? [$omemo ListLabels $devices] : {}}]
        set item [deviceListToNode $p $devices $labels]
        $omemo OwnFlight $p $devices
        $self Publish [devicesNode $p] current $item 0 \
            [mymethod OnDevicelistPublished $p $devices $labels [$omemo OwnListCount $p]]
    }

    # This device's label: the user's (omemo.device_label), else the client's
    # name; at most 53 code points, as XEP-0384 recommends.
    method OwnLabel {} {
        set label [$omemo Setting omemo.device_label]
        if {$label eq ""} { catch {set label [$client cget -client-name]} }
        return [string range $label 0 52]
    }

    # set_device_label -label L: "" goes back to the client's name. Our :2
    # list is republished with it once read this connection.
    method set_device_label {args} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set label [string range [dict getdef $args -label ""] 0 52]
        $client setting set -key omemo.device_label -value $label
        if {![$omemo IdentityLoaded] || $accountJid eq "" || $Retired} return
        set key [list $accountJid v2]
        if {![$omemo ListKnown {*}$key]} return
        set devices [$omemo ListOf {*}$key]
        if {$Device ni $devices} {
            if {[$self ListFull v2 $devices]} return
            lappend devices $Device
        }
        $self PublishDevicelist v2 $devices
        return
    }

    # A publish of our $p list answered. Recorded only on the ack, so a
    # publish that failed is made again at the next +notify or connect; and
    # only when no other list of ours came since it went out ($seq,
    # OwnListSeq): one another device of ours published meanwhile (a new
    # install adding itself) may be newer than ours on the server, or older
    # and overwritten by ours, and which it is the ack does not say, so the
    # list is read again. Writing what we sent over it would leave a
    # device whose publish crossed a new install's with a list without
    # that install until its next fresh connect, with no key for it in
    # anything it sent.
    method OnDevicelistPublished {p devices labels seq stanza} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        $omemo OwnLanded $p $devices
        # From before a retire, with this device on: the retire waits for it.
        if {$Device in $devices} { $omemo RetireLanded $p }
        if {[xsearch $stanza -get @type] ne "error"} {
            if {[$omemo OwnListCount $p] != $seq} {
                jlog debug "OMEMO own $p device list changed while our publish was out;\
                    reading it again"
                $omemo FetchDevicelist $accountJid $p
                return
            }
            $omemo OwnListIs $p $devices
            if {[prof $p labels]} { $omemo OwnLabelsAre $labels }
            return
        }
        jlog warn "OMEMO $p device list publish rejected\
            ([xsearch $stanza error -get @type]: [xsearch $stanza error * -gather tag])"
        # A list without this device came meanwhile and was left to this
        # answer (OwnListRight).
        if {[$omemo OwnListCount $p] != $seq} { $omemo FetchDevicelist $accountJid $p }
    }

    # Publish $item under $node with an open access model, so peers not
    # subscribed to our presence can read our keys, through pubsub
    # publishItem: a node that refuses the options (one made otherwise, or
    # MongooseIM's, which refuses them on every node that exists) is
    # configured to them and published again, and goes out without options
    # when the server will not have them. $maxItems asks for max_items=max,
    # which :2's one bundles node needs.
    method Publish {node itemId item maxItems onDone} {
        set fields [publishFields $maxItems]
        if {$maxItems && $Unsure
                && [$client pubsub ownFeature $::xmpp::client::omemo::CONFIG_NODE_MAX] eq "unknown"} {
            dict set fields pubsub#max_items $::xmpp::client::omemo::MAX_ITEMS_NUMBER
        }
        $client pubsub publishItem $node [j item -id $itemId { j #as-is $item }] $fields \
            [mymethod OnPublished [$omemo Generation] $onDone $node]
    }

    proc publishFields {maxItems} {
        set fields {pubsub#access_model open}
        if {$maxItems} { lappend fields pubsub#max_items max }
        return $fields
    }

    # A publish's ack, to $onDone unless the connection it belongs to is gone.
    method OnPublished {gen onDone node stanza} {
        if {[$omemo Stale $gen "publish of $node"]} return
        {*}$onDone $stanza
    }

    # Our bundle: fetched first and published only when the server's differs,
    # so a reconnect is not a write. With $holdList our list under $p waits
    # for it (ListHeld).
    method PublishBundle {p {holdList 0}} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {![$omemo IdentityLoaded] || $Retired == 2} return
        if {$holdList} { dict set ListHeld $p [dict getdef $ListHeld $p 0] }
        $omemo PepGet $accountJid [bundleQuery $p $Device] \
            [mymethod AfterFetchOwnBundle [$omemo Generation] $p $holdList]
    }

    method AfterFetchOwnBundle {gen p holdList stanza} {
        set Device [$omemo DeviceId]
        if {[$omemo Stale $gen "own $p bundle"]} return
        if {![$omemo IdentityLoaded]} return
        # Retired since: nothing goes up again.
        if {$Retired == 2} {
            if {$holdList} { $self ReleaseOwnList $p }
            return
        }
        set gone [$omemo unpublished $p]
        set local [$self OwnBundle $p]
        if {[xsearch $stanza -get @type] eq "error"} {
            # No node yet: publish to create it. Anything else: leave it to
            # the next connect or pre-key use.
            if {![llength [xsearch $stanza error item-not-found]]} {
                jlog debug "OMEMO $p own bundle fetch failed\
                    ([xsearch $stanza error * -gather tag]); not publishing"
                if {$holdList} { $self ReleaseOwnList $p }
                return
            }
            $self BundleIs $p 0
            $self DoPublishBundle $p $local $holdList $gone
            return
        }
        set server [$omemo FindBundle $stanza $p $Device]
        set readable [expr {$server ne "" && ![catch {bundleFromNode $server $p} published]}]
        # An older one of ours counts too: we hold what it offers.
        $self BundleIs $p [expr {$readable
            && [dict get $published identity_key] eq [dict get $local identity_key]}]
        if {$readable && [sameBundle $published $local]} {
            $omemo SpentPublished $p $gone
            if {$holdList} { $self ReleaseOwnList $p }
            return
        }
        $self DoPublishBundle $p $local $holdList $gone
    }

    # Our bundle as bundleFromNode reads one: the ratchet's keys, each in
    # its wire form (keyPrefix), the identity in the profile's own (Ed25519
    # under :2) and the signature the profile's.
    method OwnBundle {p} {
        set popt [popt $p]
        set b [tacky::omemo::ratchet store bundle [$omemo RatchetStore] {*}$popt]
        set spk [dict get $b signed_prekey]
        set t [prof $p keyPrefix]
        dict create profile $p \
            identity_key      $t[tacky::omemo::ratchet store identity [$omemo RatchetStore] {*}$popt] \
            signed_pre_key    $t[dict get $spk key] \
            signed_pre_key_id [dict get $spk id] \
            signature         [dict get $spk signature] \
            prekeys           [lmap k [dict get $b prekeys] {
                dict create id [dict get $k id] key $t[dict get $k key]
            }]
    }

    # The bundles of an identity just made, and our lists after them
    # (ListHeld). Not read first: the id is on none of our lists, so what a
    # bundle under it might hold is nobody's. With FIRST_PREKEYS pre-keys
    # each, the rest FIRST_FILL_MS later, or with the republish of the first
    # one spent: until the lists are out nobody can write to this device, and
    # what goes up before them is held to the server's limit (Prosody
    # 10 kB/s, ejabberd 3 kB/s, a whole bundle up to 9.5 kB).
    method PublishFirstBundles {} {
        if {$Retired == 2} return
        foreach p $::xmpp::client::omemo::PROFILES {
            dict set ListHeld $p [dict getdef $ListHeld $p 0]
        }
        foreach p $::xmpp::client::omemo::PROFILES {
            set bundle [$self OwnBundle $p]
            dict set bundle prekeys [lrange [dict get $bundle prekeys] 0 $::xmpp::client::omemo::FIRST_PREKEYS-1]
            $self DoPublishBundle $p $bundle 1
        }
        tacky::clock after cancel $RepublishToken
        set RepublishAt [expr {[tacky::clock milliseconds] + $::xmpp::client::omemo::FIRST_FILL_MS}]
        set RepublishToken [tacky::clock after $::xmpp::client::omemo::FIRST_FILL_MS [mymethod FlushPublishBundle]]
    }

    # Whether the :2 bundles node, which our devices share, is configured as
    # our publish asks: then the server refuses no options and the bundle is
    # there once its publish was read. A node of another configuration, one
    # not there, a form refused or not in yet: 0, and the lists wait for the
    # bundles' answers. Each 0.3 bundle has a node of its own, made by its
    # publish. Asked with our lists (AskAhead), for this connection's first
    # listing alone.
    variable NodeFits 0
    method AskBundlesNode {} {
        set NodeFits 0
        $client iq request -type get \
            -payload [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB_OWNER { j configure -node [bundlesNode v2] }] \
            -command [mymethod OnBundlesNode [$omemo Generation]]
    }
    method OnBundlesNode {gen stanza} {
        if {[$omemo Stale $gen "our v2 bundles node's configuration"]
                || [xsearch $stanza -get @type] eq "error"} return
        set has {}
        foreach f [xsearch $stanza pubsub configure x -ns jabber:x:data field] {
            dict set has [xsearch $f -get @var] [xsearch $f value -get body]
        }
        set NodeFits 1
        dict for {var value} [publishFields 1] {
            if {[dict getdef $has $var ""] ne $value} { set NodeFits 0 }
        }
    }

    # The lists of a device just made, written right behind its bundles
    # rather than after their answers, a round trip and an archive page's
    # work later: a server takes one stream's stanzas in order (RFC 6120
    # 10.1), so it has the bundles before it tells a peer of the device.
    # Only where the bundle's publish is not refused first (NodeFits).
    method ListsBehindBundles {} {
        if {!$NodeFits} return
        set NodeFits 0
        foreach p $::xmpp::client::omemo::PROFILES { $self ReleaseOwnList $p }
    }

    # Whether a device made on this connection is still to be put on our
    # lists: what other modules publish and can wait does so
    # (omemo:<ListsOut> ends it), FIRST_LIST_HOLD_MS at most.
    method FirstListing {} { return $First }
    method FirstListingBegins {} {
        set First 1
        tacky::clock after cancel $FirstTimer
        set FirstTimer [tacky::clock after $::xmpp::client::omemo::FIRST_LIST_HOLD_MS [mymethod FirstListingEnds]]
    }
    method FirstListingEnds {} {
        if {!$First} return
        $self NoFirstListing
        $client bus publish omemo:<ListsOut>
    }
    method NoFirstListing {} {
        set First 0
        tacky::clock after cancel $FirstTimer
        set FirstTimer ""
    }

    # A bundle our lists wait for, its publish unanswered for
    # BUNDLE_ANSWER_MS: a server that lost the request would have the lists
    # wait for its timeout. Our bundle is read, and goes up again when it is
    # not there as it should be; once a connection.
    variable AskedAgain {}
    variable AnswerTimers {}
    method AwaitBundleAnswer {p} {
        if {$p in $AskedAgain || [dict exists $AnswerTimers $p]} return
        dict set AnswerTimers $p [tacky::clock after $::xmpp::client::omemo::BUNDLE_ANSWER_MS \
            [mymethod BundleUnanswered [$omemo Generation] $p]]
    }
    method BundleUnanswered {gen p} {
        dict unset AnswerTimers $p
        if {[$omemo Stale $gen "$p bundle's publish"]
                || ![dict exists $ListHeld $p] || $p in $BundlesUp} return
        lappend AskedAgain $p
        jlog inform "OMEMO $p bundle: no answer to its publish yet, our lists wait for it; looking whether it is there"
        $self PublishBundle $p 1
    }

    # The :2 bundle asks max_items "max", which Openfire before OF-3416
    # (every release through 5.1.x) never answers: until our server's
    # disco#info has said whether it takes it (pubsub.tcl MaxItemsFor), the
    # bundle waits, unless the node is there and has it (NodeFits). Our lists
    # wait for its answer then anyhow. Without the features in
    # FEATURES_WAIT_MS it asks a number. 1 when the bundle waits.
    variable Parked {}
    variable ParkedTimer ""
    variable Unsure 0
    method AwaitFeatures {p bundle holdList gone} {
        if {[prof $p perDevice] || $NodeFits || $Unsure
                || [catch {$client pubsub ownAwaited} awaited] || $awaited ne "1"} { return 0 }
        if {[llength $Parked]} { set holdList [expr {$holdList || [lindex $Parked 2]}] }
        set Parked [list $p $bundle $holdList $gone]
        if {$ParkedTimer eq ""} {
            set ParkedTimer [tacky::clock after $::xmpp::client::omemo::FEATURES_WAIT_MS [mymethod FeaturesTold]]
        }
        return 1
    }
    method FeaturesTold {args} {
        if {![llength $Parked]} return
        set parked $Parked
        $self Unpark
        if {[$client pubsub ownFeature $::xmpp::client::omemo::CONFIG_NODE_MAX] eq "unknown"} { set Unsure 1 }
        $self DoPublishBundle {*}$parked
    }
    method Unpark {} {
        set Parked {}
        tacky::clock after cancel $ParkedTimer
        set ParkedTimer ""
    }

    # $gone: the spent pre-keys $bundle leaves out (AfterFetchOwnBundle).
    method DoPublishBundle {p bundle {holdList 0} {gone {}}} {
        if {[$self AwaitFeatures $p $bundle $holdList $gone]} return
        if {$holdList} { $self AwaitBundleAnswer $p }
        set Device [$omemo DeviceId]
        set perDevice [prof $p perDevice]
        $self Publish [bundlesNode $p $Device] [expr {$perDevice ? "current" : $Device}] \
            [bundleToNode $bundle] [expr {!$perDevice}] \
            [mymethod OnBundlePublished $p $holdList $gone]
    }

    method OnBundlePublished {p holdList gone stanza} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {[xsearch $stanza -get @type] eq "error"} {
            # The server keeps the bundle before, and what it offers stays
            # held until a later one is up.
            jlog warn "OMEMO $p bundle publish rejected\
                ([xsearch $stanza error -get @type]: [xsearch $stanza error * -gather tag])"
        } elseif {![$omemo IdentityLoaded]} {
            return
        } else {
            $omemo SpentPublished $p $gone
            # Retired while it was going out: it may have landed after the
            # bundle was removed.
            if {$Retired == 2 && $Device ni [$omemo ListOf $accountJid $p]} {
                $client iq request -type set -payload [$omemo OwnBundleRemoval $p]
            } else {
                $self BundleIs $p 1
            }
        }
        # Refused: the list goes out all the same rather than leave this
        # device off it.
        if {$holdList} { $self ReleaseOwnList $p }
    }

    # Our bundle under $p is up (or will not be). Once every held profile's
    # is, each list held goes out if one waits, built from the list as it
    # stands now, less this connection's prunes, with this device on it
    # unless retired.
    method ReleaseOwnList {p} {
        set accountJid [$omemo AccountJid]
        if {![dict exists $ListHeld $p]} return
        if {$p ni $BundlesUp} { lappend BundlesUp $p }
        foreach q [dict keys $ListHeld] {
            if {$q ni $BundlesUp} return
        }
        set held $ListHeld
        set ListHeld {}
        set BundlesUp {}
        set woken 0
        dict for {q waiting} $held {
            if {$waiting eq "0" || ![$omemo IdentityLoaded]} continue
            set devices [$omemo ListOf $accountJid $q]
            set out [$self OwnListNow $q]
            if {$out ne $devices || $waiting eq "label"} { $self PublishDevicelist $q $out }
            if {$waiting eq "1"} { set woken 1 }
        }
        # The sends RequireOwnListed held go out behind the lists' publishes
        # on the stream, so the server has us listed before a peer reads them.
        if {$woken} { $client bus publish omemo:<SelfReady> }
        $self FirstListingEnds
    }

    # A key exchange spent one of our pre-keys: our bundles go up again,
    # at once after a quiet REPUBLISH_MIN_MS, else once that long after the
    # last time (REPUBLISH_URGENT_MS while REPUBLISH_URGENT_SPENT or more
    # were spent since), one republish for all spent meanwhile. What a
    # bundle still offers is held until then (SpentPublished).
    method SchedulePublishBundle {} {
        incr SpentSince
        set now [tacky::clock milliseconds]
        set gap [expr {$SpentSince >= $::xmpp::client::omemo::REPUBLISH_URGENT_SPENT
            ? $::xmpp::client::omemo::REPUBLISH_URGENT_MS : $::xmpp::client::omemo::REPUBLISH_MIN_MS}]
        set at [expr {$LastRefill == 0 ? $now : max($now, $LastRefill + $gap)}]
        if {$RepublishToken ne ""} {
            if {$at >= $RepublishAt} return
            tacky::clock after cancel $RepublishToken
        }
        set RepublishAt $at
        if {$at <= $now} {
            set RepublishToken [tacky::clock after idle [mymethod FlushPublishBundle]]
        } else {
            jlog debug "OMEMO $SpentSince pre-key(s) spent since our bundles went up; again in [expr {($at - $now) / 1000}] s"
            set RepublishToken [tacky::clock after [expr {$at - $now}] [mymethod FlushPublishBundle]]
        }
    }

    method FlushPublishBundle {} {
        set RepublishToken ""
        set RepublishAt 0
        set LastRefill [tacky::clock milliseconds]
        set SpentSince 0
        foreach p $::xmpp::client::omemo::PROFILES { $self PublishBundle $p }
    }

    # Take $dev off our $p list. The prunes of a burst go out as one publish,
    # and later ones this connection leave the earlier out too, so one not
    # acknowledged yet is not put back.
    method PruneOwnDevice {dev p {why ""}} {
        set accountJid [$omemo AccountJid]
        if {![$omemo ListKnown $accountJid $p]} return
        if {$dev ni [$omemo ListOf $accountJid $p]} return
        if {$why eq ""} { set why "has no $p bundle" }
        jlog inform "OMEMO our device $dev $why; taking it off our $p device list"
        dict lappend OwnPruned $p $dev
        if {$OwnPruneToken eq ""} {
            set OwnPruneToken [tacky::clock after idle [mymethod FlushOwnPrunes]]
        }
    }

    # The list a prune goes out on is read from the server first: one built
    # from the list as this connection last heard it would put back what
    # that missed, and take a device added since (a new install) off with
    # the pruned one.
    method FlushOwnPrunes {} {
        set accountJid [$omemo AccountJid]
        set OwnPruneToken ""
        if {![$omemo IdentityLoaded]} return
        dict for {p pruned} $OwnPruned {
            set key [list $accountJid $p]
            if {![$omemo ListKnown {*}$key]} continue
            # Our bundle under $p is still going out: ReleaseOwnList
            # publishes.
            if {[dict exists $ListHeld $p]} {
                dict set ListHeld $p 1
                continue
            }
            if {![llength [lmap d [$omemo ListOf {*}$key] { if {$d ni $pruned} continue; set d }]]} continue
            $omemo FetchDevicelist $accountJid $p [mymethod PublishPrunes]
        }
    }

    # Our $p list as just read ($known), less this connection's prunes; a
    # list that cannot be read is left as it is.
    method PublishPrunes {jid p devices known {final 0}} {
        set accountJid [$omemo AccountJid]
        if {!$known || ![$omemo IdentityLoaded]} return
        set key [list $accountJid $p]
        if {![$omemo ListKnown {*}$key]} return
        if {[dict exists $ListHeld $p]} {
            dict set ListHeld $p 1
            return
        }
        set pruned [dict getdef $OwnPruned $p {}]
        if {![llength [lmap d [$omemo ListOf {*}$key] { if {$d ni $pruned} continue; set d }]]} return
        $self PublishDevicelist $p [$self OwnListNow $p]
    }

    # Our $p list as it is to stand: less the devices taken off it, with this
    # one unless it is retired (our republish with it may still be in
    # flight).
    method OwnListNow {p} {
        set pruned [dict getdef $OwnPruned $p {}]
        set out [lmap d [$omemo ListOf [$omemo AccountJid] $p] { if {$d in $pruned} continue; set d }]
        set own [$omemo DeviceId]
        if {!$Retired && $own ni $out && ![$self ListFull $p $out]} { lappend out $own }
        return $out
    }

    # Nothing is encrypted from this device while a list of ours that is to
    # name it waits for our bundles (ListHeld): a peer finds a sender by our
    # lists, and one that read them before we are on them cannot open what
    # we sent. ReleaseOwnList's <SelfReady> wakes the sends held.
    method RequireOwnListed {} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        dict for {p waiting} $ListHeld {
            if {$waiting eq "1" && !$Retired
                    && $Device ni [$omemo ListOf $accountJid $p]} {
                return -code error -errorcode TACKY_OMEMO_NOT_READY \
                    "our device is not on our $p device list yet"
            }
        }
    }

    # What the wipe and the retiring (wipe.tcl, retire.tcl) share with the
    # rest: whether one of them runs, ON 1 or 0 to say so, since neither
    # starts while the other is out; and the ids a wipe takes off our $p
    # list meanwhile, with no arguments none any more.
    method ByHand {{on ""}} {
        if {$on ne ""} { set Wiping $on }
        return $Wiping
    }
    method OffByHand {{p ""} {devices {}}} {
        if {$p eq ""} { set Wiped {} } else { dict set Wiped $p $devices }
    }

    # The mark of a device off our lists by its own doing (Retired), $n to
    # set it.
    method Retired {{n ""}} {
        if {$n ne ""} { set Retired $n }
        return $Retired
    }
    # The connection is gone. A republish waiting goes with it: the next
    # <Ready> puts our bundle up as it stands (still); and later in the
    # disconnect what was held for this connection (down).
    method still {} {
        $self NoFirstListing
        tacky::clock after cancel $RepublishToken
        set RepublishToken ""
        set RepublishAt 0
        set BundlesUp {}
        dict for {p timer} $AnswerTimers { tacky::clock after cancel $timer }
        set AnswerTimers {}
        set AskedAgain {}
        $self Unpark
        set Unsure 0
    }
    method down {} {
        set ListHeld {}
        set NodeFits 0
        set LabelFixed 0
        set BundleThere {}
        set ListedTold ""
    }
    # The pre-keys counted, and the bundles, were of the keys that are gone.
    method closed {} {
        set SpentSince 0
        set BundleThere {}
        $self Unpark
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_publish { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
