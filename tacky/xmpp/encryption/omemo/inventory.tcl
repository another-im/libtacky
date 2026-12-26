if 0 {
    tacky_omemo_inventory - what our account published, read from the
    server now: the OMEMO module's part `inventory`.

    Both device lists, the OMEMO 2 bundles node and every 0.3 bundle's
    node, whatever this device believes of them; a reading changes nothing
    here. It answers own_devices, and is what a wipe goes by (wipe.tcl).
}

tacky::type tacky_omemo_inventory {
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

    variable Inventories {}
    variable InventorySerial 0

    # own_devices: our published identities under both profiles, read from the
    # server now: one per device id a list of ours names or that has a bundle,
    # and this device whatever the server holds.
    method own_devices {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client omemo own_devices $opts(-command) $opts(-onerror)]
        $self TakeInventory [mymethod OnOwnDevicesInventory $opts(-command) $opts(-onerror)]
    }

    method OnOwnDevicesInventory {cb onerr inv err} {
        if {$err ne ""} {
            answerError $onerr {OMEMO OWN_UNREADABLE} $err
            return
        }
        answer $cb [$self OwnDeviceRows $inv]
    }

    method OwnDeviceRows {inv} {
        set accountJid [$omemo AccountJid]
        set own [$omemo DeviceId]
        # Its trust and last activity here, as trust_list's rows have them.
        set known [$omemo RowsOf $accountJid]
        set rows [list]
        foreach dev [inventoryDevices $inv $own] {
            set label ""
            set entry [dict getdef [dict get $inv labels] $dev {}]
            if {$entry ne ""} { set label [dict get $entry label] }
            lappend rows [dict create \
                device      $dev \
                this        [expr {$dev == $own}] \
                lists       [lmap p {legacy v2} {
                    if {$dev ni [dict get $inv lists $p]} continue
                    set p
                }] \
                bundles     [lmap p {legacy v2} {
                    if {$dev ni [dict get $inv bundles $p]} continue
                    set p
                }] \
                label       $label \
                fingerprint [$self OwnDeviceFingerprint $inv $dev $own] \
                trust       [dict getdef $known $dev trust ""] \
                last_active [dict getdef $known $dev last_active 0] \
                {*}[$omemo ResourceOf $dev]]
        }
        return $rows
    }

    # The fingerprint a device of ours is known by: this device's own, its 0.3
    # bundle's key, else the one on record, "" for none (a :2 bundle carries
    # the Ed25519 form, whose hex is not this fingerprint).
    method OwnDeviceFingerprint {inv dev own} {
        set accountJid [$omemo AccountJid]
        if {[$omemo IdentityLoaded] && $dev == $own} { return [$omemo own_fingerprint] }
        set key [raw [dict getdef [dict get $inv keys] $dev ""]]
        if {[string length $key] == 32} { return [binary encode hex $key] }
        if {![$omemo IdentityLoaded]} { return "" }
        return [$omemo Fingerprint $accountJid $dev]
    }

    # ---- reading what we have published (TakeInventory) ----

    # Read everything our account published under both profiles (both lists,
    # the :2 bundles node, and each 0.3 bundle node disco#items on our JID
    # shows, or every device the rest names where it shows none), then
    #   {*}$cb $inventory $error
    # $error is "" or what could not be read; item-not-found is an answer.
    # $inventory:
    #   lists    profile -> devices on that list
    #   labels   device -> {label L labelsig S}, the :2 list's
    #   bundles  profile -> devices with a bundle under it
    #   v2items  the item ids on the :2 bundles node
    #   keys     device -> its 0.3 bundle's identity key
    method TakeInventory {cb} {
        set accountJid [$omemo AccountJid]
        set n [incr InventorySerial]
        dict set Inventories $n [dict create cb $cb pending 0 phase 1 error "" \
            lists {legacy {} v2 {}} labels {} bundles {legacy {} v2 {}} \
            v2items {} keys {} nodes "unknown"]
        foreach p {legacy v2} {
            $self InventoryAsk $n [itemsQuery [devicesNode $p]] [list InventoryList $p]
        }
        $self InventoryAsk $n [itemsQuery [bundlesNode v2]] InventoryV2Bundles
        $self InventoryAsk $n [j query -ns $::xmpp::client::omemo::NS_DISCO_ITEMS] \
            InventoryNodes $accountJid
    }

    method InventoryAsk {n payload handler {to ""}} {
        dict update Inventories $n inv { dict incr inv pending }
        set to [expr {$to eq "" ? {} : [list -to $to]}]
        $client iq request -type get {*}$to -payload $payload \
            -command [mymethod OnInventoryReply $n $handler]
    }

    method OnInventoryReply {n handler stanza} {
        if {![dict exists $Inventories $n]} return
        $self {*}$handler $n $stanza
        dict update Inventories $n inv { dict incr inv pending -1 }
        set inv [dict get $Inventories $n]
        if {[dict get $inv pending] > 0} return
        if {[dict get $inv phase] == 1 && [dict get $inv error] eq ""} {
            dict set Inventories $n phase 2
            $self InventoryLegacyBundles $n
            if {[dict get $Inventories $n pending] > 0} return
            set inv [dict get $Inventories $n]
        }
        dict unset Inventories $n
        set cb [dict get $inv cb]
        set err [dict get $inv error]
        foreach k {cb pending phase error nodes} { dict unset inv $k }
        {*}$cb $inv $err
    }

    # What could not be read; the first is what the caller hears.
    method InventoryFailed {n what stanza} {
        set cond [errorCondition $stanza]
        jlog warn "OMEMO reading our $what: $cond"
        if {[dict get $Inventories $n error] eq ""} {
            dict set Inventories $n error "our $what could not be read: $cond"
        }
    }

    method InventoryList {p n stanza} {
        set cond [errorCondition $stanza]
        if {$cond eq "item-not-found"} return
        if {$cond ne ""} { $self InventoryFailed $n "$p device list" $stanza; return }
        set node [listElementOf $stanza $p]
        if {$node eq ""} return
        set labels {}
        if {[catch {deviceListFromNode $node skipped labels} devices]} {
            jlog warn "OMEMO our $p device list unreadable: $devices"
            set devices {}
        }
        dict set Inventories $n lists $p $devices
        if {[prof $p labels]} { dict set Inventories $n labels $labels }
    }

    method InventoryV2Bundles {n stanza} {
        set cond [errorCondition $stanza]
        if {$cond eq "item-not-found"} return
        if {$cond ne ""} { $self InventoryFailed $n "OMEMO 2 bundles" $stanza; return }
        set ids {}
        set with {}
        foreach item [xsearch $stanza pubsub items item] {
            set id [xsearch $item -get @id]
            if {![isWireId $id]} continue
            lappend ids $id
            if {[llength [xsearch $item bundle -ns [ns v2]]]} { lappend with $id }
        }
        dict set Inventories $n v2items $ids
        dict set Inventories $n bundles v2 $with
    }

    # disco#items on our JID: the PEP nodes we own, the 0.3 bundle nodes among
    # them. A server that does not answer costs a fetch per device.
    method InventoryNodes {n stanza} {
        if {[errorCondition $stanza] ne ""} return
        set prefix [prof legacy bundles]
        set devs {}
        foreach item [xsearch $stanza query item] {
            set node [xsearch $item -get @node]
            if {![string match $prefix* $node]} continue
            set id [string range $node [string length $prefix] end]
            if {[isWireId $id] && $id > 0} { lappend devs $id }
        }
        dict set Inventories $n nodes $devs
    }

    method InventoryLegacyBundles {n} {
        set inv [dict get $Inventories $n]
        set own [$omemo DeviceId]
        set nodes [dict get $inv nodes]
        set want [lsort -unique -integer [concat \
            [dict get $inv lists legacy] [dict get $inv lists v2] \
            [dict get $inv bundles v2] [expr {$nodes eq "unknown" ? {} : $nodes}] \
            [expr {$own ? [list $own] : {}}]]]
        foreach dev $want {
            if {$nodes ne "unknown" && $dev ni $nodes} continue
            $self InventoryAsk $n [itemsQuery [bundlesNode legacy $dev]] \
                [list InventoryLegacyBundle $dev]
        }
    }

    method InventoryLegacyBundle {dev n stanza} {
        set cond [errorCondition $stanza]
        if {$cond eq "item-not-found"} return
        if {$cond ne ""} { $self InventoryFailed $n "legacy bundle of $dev" $stanza; return }
        set bnode [$omemo FindBundle $stanza legacy $dev]
        if {$bnode eq ""} return
        set have [dict get $Inventories $n bundles legacy]
        dict set Inventories $n bundles legacy [linsert $have end $dev]
        set ik [lindex [xsearch $bnode identityKey] 0]
        if {$ik ne "" && ![catch {::xmpp::client::omemo::b64in [dict get $ik body]} key]} {
            dict set Inventories $n keys $dev $key
        }
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_inventory { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
