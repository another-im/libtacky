if 0 {
    tacky_omemo_retire - this device signed out, for a host about to remove
    the account: the OMEMO module's part `retiring`.

    A machine of its own, and not the wipe's: it reads our lists, publishes
    each AS IT WAS READ less this device's element (what this device cannot
    read stays on it), removes the bundles, and looks again until no list
    names this device, since a list has no compare-and-swap. The answer has
    the wipe's shape. Neither runs while the other does (ByHand).
}

tacky::type tacky_omemo_retire {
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

    # The `retire` in flight, {} for none (see the method), and its serial;
    # how often this connection took this device off a list that came to name
    # it again, by profile, and the profiles whose list is being read for it.
    variable Retire {}
    variable RetireSerial 0
    variable RetireAgain {}
    variable RetireLooking {}

    # ---- this device signed out (retire) ----
    #
    # retire: this device off both of our lists and its bundles removed, for a
    # host about to remove the account, answered with an OmemoWipe: a row per
    # profile. Its keys and sessions stay here; `account remove` does not call
    # this itself.
    #
    #   read    both lists are read. One that cannot be read ends it with
    #           nothing changed ({OMEMO OWN_UNREADABLE}); one that another
    #           device changed while the other was being read is read again.
    #   write   each list that names this device goes out as it was read, less
    #           this device's element: every other entry as its device wrote it.
    #           An empty list is published empty, which tells peers.
    #   remove  the bundle goes under each profile whose list no longer names
    #           this device; under one that kept it (the publish refused) the
    #           bundle is `kept`, since peers still encrypt to it.
    #
    # PEP has no compare-and-swap: a list another device publishes between our
    # read and our publish is written over. Its +notify comes ahead of our
    # publish's ack, so the list is read once more then, and what ours lost
    # is put back (RetireRead2). A list can also come to name this device after
    # it was read or its publish acked: a publish of ours from before the
    # retire (ReleaseOwnList, just after a connect), or another device's
    # built from the older list. So before the answer each list known to name
    # this device again is read and published without it, RETIRE_ROUNDS times
    # at most; one that still names it then is `conflict` (RetireCheck).
    # Retired (2), nothing here puts this device or
    # its bundles back before the next <Ready> (PublishDevicelist,
    # PublishBundle), and a list that comes to name it again, written by a
    # device that had the older one, is read and published without it
    # (RetireLook).
    #
    # Retire: {n N cb C onerr E phase read|write pending N round N
    #   lists {p {node X devices L}} seq {p N} came {p L} look {p L} looks {p N}
    #   results {p {list S bundle S}}}; look: the lists to read again before
    #   the answer, each with the devices ours was written over.
    method retire {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client omemo retire $opts(-command) $opts(-onerror)]
        if {![$omemo IdentityLoaded] || ![$omemo Online]} {
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        if {[$omemo ByHand]} {
            return -code error -errorcode {OMEMO BUSY} "a wipe is already running"
        }
        $omemo ByHand 1
        set Retire [dict create n [incr RetireSerial] cb $opts(-command) onerr $opts(-onerror) \
            phase read pending 0 round 0 lists {} seq {} came {} look {} looks {} results {}]
        $self RetireRead $::xmpp::client::omemo::PROFILES
        return
    }

    method RetireRead {ps} {
        dict incr Retire round
        dict incr Retire pending [llength $ps]
        foreach p $ps {
            dict set Retire seq $p [$omemo OwnListCount $p]
            $client iq request -type get -payload [itemsQuery [devicesNode $p]] \
                -command [mymethod OnRetireRead [dict get $Retire n] $p]
        }
    }

    # Whether the retire $n is the one in flight.
    method Retiring {n} { expr {[dict getdef $Retire n 0] == $n} }

    method OnRetireRead {n p stanza} {
        if {![$self Retiring $n]} return
        set cond [errorCondition $stanza]
        if {$cond ni {"" item-not-found}} {
            $self RetireRefused "our $p device list could not be read: $cond"
            return
        }
        set node [expr {$cond eq "" ? [listElementOf $stanza $p] : ""}]
        if {$node eq "" && $cond eq "" && [llength [xsearch $stanza pubsub items item]]} {
            $self RetireRefused "our $p device list could not be read: its item holds no list"
            return
        }
        dict set Retire lists $p [dict create node $node \
            devices [expr {$node eq "" ? {} : [deviceListFromNode $node]}]]
        dict incr Retire pending -1
        if {[dict get $Retire pending] > 0} return
        set moved [lmap q $::xmpp::client::omemo::PROFILES {
            if {[$omemo OwnListCount $q] == [dict get $Retire seq $q]} continue
            set q
        }]
        if {[llength $moved]} {
            if {[dict get $Retire round] >= $::xmpp::client::omemo::RETIRE_ROUNDS} {
                $self RetireRefused "our device lists keep changing"
                return
            }
            $self RetireRead $moved
            return
        }
        $self RetireWrite
    }

    # Nothing was changed.
    method RetireRefused {message} {
        set onerr [dict get $Retire onerr]
        set Retire {}
        $omemo ByHand 0
        answerError $onerr {OMEMO OWN_UNREADABLE} $message
    }

    method RetireWrite {} {
        set Device [$omemo DeviceId]
        $omemo Retired 2
        dict set Retire phase write
        # One for this loop, so that no answer ends it before all are out.
        dict set Retire pending 1
        set n [dict get $Retire n]
        foreach p $::xmpp::client::omemo::PROFILES {
            dict set Retire results $p [dict create list absent bundle pending]
            set devices [dict get $Retire lists $p devices]
            if {$Device ni $devices} {
                $self RetireBundle $p
                continue
            }
            dict set Retire results $p list pending
            $self RetireList $p [dict get $Retire lists $p node] $devices {}
        }
        $self RetireOpDone
    }

    # Our $p list as read ($node, naming $devices) published without this
    # device, every other element as it was, and with the devices $lost.
    method RetireList {p node devices lost} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set left [concat [lsearch -all -inline -not -exact $devices $Device] $lost]
        if {[llength $lost] || $node eq ""} {
            set add [deviceListToNode $p $lost [$omemo LabelsOf $accountJid]]
            if {$node eq ""} { set node $add } else { dict lappend node children {*}[dict get $add children] }
        }
        dict set node children [lmap c [dict get $node children] {
            if {[dict getdef $c tag ""] eq "device" && [isDeviceId [xsearch $c -get @id]]
                    && [xsearch $c -get @id] == $Device} continue
            set c
        }]
        dict unset Retire came $p
        $omemo OwnFlight $p $left
        dict incr Retire pending
        $omemo Publish [devicesNode $p] current $node 0 \
            [mymethod OnRetireList [dict get $Retire n] $p $left]
    }

    method OnRetireList {n p left stanza} {
        set Device [$omemo DeviceId]
        $omemo OwnLanded $p $left
        if {![$self Retiring $n]} return
        set cond [errorCondition $stanza]
        set first [expr {[dict get $Retire results $p list] eq "pending"}]
        if {$cond ne ""} {
            jlog warn "OMEMO retiring this device from our $p device list: $cond"
            dict set Retire results $p list $cond
            if {$first} { dict set Retire results $p bundle kept }
            $self RetireOpDone
            return
        }
        dict set Retire results $p list removed
        if {$first} { $self RetireBundle $p }
        if {[dict exists $Retire came $p]} {
            # Ours was written over a list that came after the read, or it
            # over ours: read which.
            dict set Retire look $p [lmap d [dict get $Retire came $p] {
                if {$d == $Device || $d in $left} continue
                set d
            }]
        } else {
            $omemo OwnListIs $p $left
        }
        $self RetireOpDone
    }

    # Nothing out any more: each list that was changed meanwhile, or is known
    # to name this device, is read again; with none the retire ends. A
    # publish of ours from before it, still out with this device on, is
    # waited for (OnDevicelistPublished).
    method RetireCheck {} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {[dict getdef $Retire phase ""] ne "write" || [dict get $Retire pending] > 0} return
        foreach p $::xmpp::client::omemo::PROFILES {
            foreach flying [$omemo OwnFlying $p] { if {$Device in $flying} return }
        }
        foreach p $::xmpp::client::omemo::PROFILES {
            if {[dict get $Retire results $p list] ni {removed absent}} continue
            if {![dict exists $Retire look $p]
                    && $Device ni [$omemo ListOf $accountJid $p]} continue
            if {[dict getdef $Retire looks $p 0] >= $::xmpp::client::omemo::RETIRE_ROUNDS} {
                jlog warn "OMEMO our $p device list keeps naming this device, retired"
                dict set Retire results $p list conflict
                continue
            }
            set lost [dict getdef $Retire look $p {}]
            dict unset Retire look $p
            dict set Retire looks $p [expr {[dict getdef $Retire looks $p 0] + 1}]
            dict incr Retire pending
            $client iq request -type get -payload [itemsQuery [devicesNode $p]] \
                -command [mymethod RetireRead2 [dict get $Retire n] $p $lost]
        }
        if {[dict get $Retire pending] <= 0} { $self FinishRetire }
    }

    method RetireRead2 {n p lost stanza} {
        set Device [$omemo DeviceId]
        if {![$self Retiring $n]} return
        set cond [errorCondition $stanza]
        if {$cond ni {"" item-not-found}} {
            jlog warn "OMEMO our $p device list could not be read again: $cond"
            dict set Retire results $p list $cond
            $self RetireOpDone
            return
        }
        set node [expr {$cond eq "" ? [listElementOf $stanza $p] : ""}]
        set devices [expr {$node eq "" ? {} : [deviceListFromNode $node]}]
        set lost [lmap d $lost { if {$d in $devices} continue; set d }]
        if {$Device in $devices || [llength $lost]} {
            $self RetireList $p $node $devices $lost
        } else {
            $omemo OwnListIs $p $devices
        }
        $self RetireOpDone
    }

    # A list of ours names this device though it is retired: read, and
    # published without it if it still does. While a retire is out, it looks
    # itself (RetireCheck).
    method RetireLook {p} {
        set accountJid [$omemo AccountJid]
        if {[dict size $Retire] || [dict exists $RetireLooking $p]} return
        dict set RetireLooking $p 1
        $omemo FetchDevicelist $accountJid $p [mymethod RetireMend]
    }

    method RetireMend {jid p devices known {final 0}} {
        set Device [$omemo DeviceId]
        dict unset RetireLooking $p
        # A list cut at the bound is not all of it (ParseDevicelist).
        if {!$known || [$omemo Retired] != 2 || $Device ni $devices
                || [llength $devices] >= $::xmpp::client::omemo::MAX_OWN_LIST_DEVICES
                || [dict getdef $RetireAgain $p 0] >= $::xmpp::client::omemo::RETIRE_ROUNDS} return
        dict incr RetireAgain $p
        $omemo PublishDevicelist $p $devices
    }

    # The request that removes this device's $p bundle: its 0.3 node, or its
    # item on the :2 node.
    method OwnBundleRemoval {p} {
        set Device [$omemo DeviceId]
        set node [bundlesNode $p $Device]
        if {[prof $p perDevice]} { return [nodeDelete $node] }
        set dev $Device
        j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
            j retract -node $node -notify true { j item -id $dev }
        }
    }

    method RetireBundle {p} {
        dict incr Retire pending
        $client iq request -type set -payload [$self OwnBundleRemoval $p] \
            -command [mymethod OnRetireBundle [dict get $Retire n] $p]
    }

    method OnRetireBundle {n p stanza} {
        if {![$self Retiring $n]} return
        set cond [errorCondition $stanza]
        if {$cond ni {"" item-not-found}} {
            jlog warn "OMEMO removing this device's $p bundle: $cond"
        }
        dict set Retire results $p bundle [expr {$cond eq "" ? "removed"
            : $cond eq "item-not-found" ? "absent" : $cond}]
        $self RetireOpDone
    }

    method RetireOpDone {} {
        dict incr Retire pending -1
        $self RetireCheck
    }

    method FinishRetire {} {
        set Device [$omemo DeviceId]
        set w $Retire
        set Retire {}
        $omemo ByHand 0
        set ok 1
        set off 0
        set rows {}
        foreach p {legacy v2} {
            if {![dict exists $w results $p]} continue
            set res [dict get $w results $p]
            if {[dict get $res bundle] ne "kept"} { set off 1 }
            foreach k {list bundle} {
                if {[dict get $res $k] ni {removed absent}} { set ok 0 }
            }
            lappend rows [dict create device $Device profile $p this 1 {*}$res]
        }
        # Taken off neither list, its bundles kept: it goes on as it was.
        if {!$off} { $omemo Retired 0 }
        answer [dict get $w cb] [dict create ok $ok renewed 0 device $Device results $rows]
    }

    # The connection went under a retire: before anything was written nothing
    # is changed, after it what the server did not answer is said so.
    method RetireCut {} {
        if {![dict size $Retire]} return
        if {[dict get $Retire phase] eq "read"} {
            $self RetireRefused "our device lists could not be read: disconnected"
            return
        }
        dict for {p res} [dict get $Retire results] {
            foreach k {list bundle} {
                if {[dict get $res $k] ne "pending"} continue
                # The bundle of a list not answered for was not asked for yet.
                dict set Retire results $p $k [expr {$k eq "bundle" && [dict get $res list] eq "pending"
                    ? "kept" : "remote-server-timeout"}]
            }
        }
        $self FinishRetire
    }
    # A new session: this device may be put on our lists again.
    method ready {} { set RetireAgain {} }
    # The connection is gone.
    method down {} {
        $self RetireCut
        set RetireLooking {}
    }
    # Another list of ours came while our own were going out: ours may be
    # written over it.
    method came {p devices} {
        if {[dict getdef $Retire phase ""] eq "write"} { dict set Retire came $p $devices }
    }
    # A publish of our $p list from before landed, with this device on: the
    # retire waits for it.
    method landed {p} {
        if {[dict getdef $Retire phase ""] ne "write"} return
        if {![dict exists $Retire look $p]} { dict set Retire look $p {} }
        $self RetireCheck
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_retire { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
