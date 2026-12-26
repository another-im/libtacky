if 0 {
    tacky_omemo_wipe - our published identities wiped by hand, one device or
    all: the OMEMO module's part `wiping`.

    A wipe reads what the server holds first (inventory.tcl) and changes
    that alone; every request is counted (Wipe pending) and the answer says
    what became of each. It must end though the connection goes: its list
    is not put up by the module's Publish, which drops an answer of a
    connection gone. This device wiped is a new identity (RenewIdentity).
}

tacky::type tacky_omemo_wipe {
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

    # =====================================================================
    # Our own identities, listed and wiped by hand
    # =====================================================================
    #
    # An account collects identities: every install publishes a device id and
    # a bundle under both profiles. What is pruned automatically
    # (OwnBundleGone, PruneIdleOwn) is conservative by design; the rest is
    # wiped by hand, all at once or one by one, under either profile. Nothing
    # here goes through FetchDevicelist or ApplyDevicelist: a listing changes
    # nothing, a wipe only what it was asked to.
    #
    #   own_devices                                  -> OmemoOwnDevice list
    #   wipe_own_device -device D ?-profile P?       -> OmemoWipe
    #   wipe_own_devices ?-profile P? ?-include_self 0|1?   -> OmemoWipe
    #   retire                                       -> OmemoWipe (below)
    #
    # P is legacy, v2 or both (the default). Each reads the server first and
    # answers through -command; a refusal before anything changed goes to
    # -onerror (a wipe running, no identity, no such device, our publications
    # unreadable), and what failed during a wipe is in its reply, per device
    # and profile.
    #
    # This device under a profile we speak cannot simply be wiped: it would
    # run on unlisted and unreachable. Wiping it (by its id, or -include_self
    # 1) is taken as a reinstall: its publications, keys and sessions go, a
    # new identity is drawn against our lists and published (RenewIdentity),
    # and the host hears <IdentityReady>; the old id leaves both lists.
    #
    # Nothing puts a wiped device back: our list's +notify republishes only to
    # add this device, and a publish built from the list before the wipe
    # leaves out what a wipe in flight takes off (PublishDevicelist, Wiped).
    # Another client still running under a wiped id puts itself back at its
    # next connect, as every client does.
    #
    # A wiped device of ours loses its session under the profile wiped and,
    # once no list of ours names it, its row (ForgetDevice).

    # wipe_own_device -device D ?-profile P?: D off our list and its bundle
    # deleted under each profile named; NO_DEVICE when it is on none of them.
    method wipe_own_device {args} {
        array set opts {-command "" -onerror "" -profile both}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client omemo wipe_own_device \
                $opts(-command) $opts(-onerror)]
        if {![info exists opts(-device)] || ![isDeviceId $opts(-device)]} {
            return -code error -errorcode {OMEMO BAD_ARGS} \
                "wipe_own_device: -device must be a device id"
        }
        $self WipeOwn [expr {$opts(-device) + 0}] $opts(-profile) 1 \
            $opts(-command) $opts(-onerror)
    }

    # wipe_own_devices ?-profile P? ?-include_self 0|1?: every device of ours
    # published under the profiles named, but this device under a profile it
    # speaks unless -include_self.
    method wipe_own_devices {args} {
        array set opts {-command "" -onerror "" -profile both -include_self 0}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client omemo wipe_own_devices \
                $opts(-command) $opts(-onerror)]
        $self WipeOwn all $opts(-profile) [string is true -strict $opts(-include_self)] \
            $opts(-command) $opts(-onerror)
    }

    method WipeOwn {which profile includeSelf cb onerr} {
        switch -- $profile {
            legacy - v2 { set profiles [list $profile] }
            both        { set profiles {legacy v2} }
            default {
                return -code error -errorcode {OMEMO BAD_ARGS} \
                    "-profile must be legacy, v2 or both, not \"$profile\""
            }
        }
        if {![$omemo IdentityLoaded]} {
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        if {[$omemo ByHand]} {
            return -code error -errorcode {OMEMO BUSY} "a wipe is already running"
        }
        $omemo ByHand 1
        $omemo TakeInventory [mymethod WipeWithInventory $which $profiles $includeSelf $cb $onerr]
    }

    # With what the server holds read: per profile, one request per change.
    # The list republished without the targets (its node deleted when none is
    # left), each bundle deleted (its 0.3 node, or its item on the :2 node,
    # the whole node when every item goes).
    method WipeWithInventory {which profiles includeSelf cb onerr inv err} {
        if {$err ne ""} {
            $omemo ByHand 0
            answerError $onerr {OMEMO OWN_UNREADABLE} $err
            return
        }
        if {![$omemo IdentityLoaded]} {
            $omemo ByHand 0
            answerError $onerr {OMEMO NOT_READY} "OMEMO is not ready"
            return
        }
        set own [$omemo DeviceId]
        # pending counts this setup too, so no answer can finish the wipe
        # before every request is out.
        set Wipe [dict create cb $cb pending 1 inv $inv results {} remaining {} own $own]
        foreach p $profiles {
            set listed [dict get $inv lists $p]
            set bundled [dict get $inv bundles $p]
            set here [lsort -unique -integer [concat $listed $bundled]]
            if {$which eq "all"} {
                set targets [lmap d $here {
                    if {$d == $own && !$includeSelf && $p in $::xmpp::client::omemo::PROFILES} continue
                    set d
                }]
            } else {
                set targets [expr {$which in $here ? [list $which] : {}}]
            }
            if {![llength $targets]} continue
            foreach d $targets {
                dict set Wipe results [list $d $p] [dict create \
                    list   [expr {$d in $listed ? "pending" : "absent"}] \
                    bundle [expr {$d in $bundled ? "pending" : "absent"}]]
            }
            set off [lmap d $targets { if {$d ni $listed} continue; set d }]
            set left [lmap d $listed { if {$d in $off} continue; set d }]
            dict set Wipe remaining $p $left
            if {[llength $off]} {
                $omemo OffByHand $p $off
                $self WipeOwnList $p $left $off [dict get $inv labels]
            }
            $self WipeOwnBundles $p [lmap d $targets {
                if {$d ni $bundled} continue
                set d
            }] [dict get $inv v2items]
        }
        if {![dict size [dict get $Wipe results]]} {
            set Wipe {}
            $omemo ByHand 0
            $omemo OffByHand
            if {$which eq "all"} {
                answer $cb [dict create ok 1 renewed 0 device $own results {}]
            } else {
                answerError $onerr {OMEMO NO_DEVICE} \
                    "device $which is on none of our [join $profiles { or }] lists\
                     and has no bundle there"
            }
            return
        }
        $self WipeOpDone
    }
    # The wipe in flight: its callback, what it read, and results {device
    # profile} -> {list S bundle S}, S pending, removed, absent (nothing to
    # remove) or the server's error condition.
    variable Wipe {}

    method WipeOwnList {p left off labels} {
        dict incr Wipe pending
        set node [devicesNode $p]
        if {![llength $left]} {
            $client iq request -type set -payload \
                [nodeDelete $node] \
                -command [mymethod OnWipeOwnList $p $left $off]
            return
        }
        # Every other entry and label as published: only the wiped go.
        set labels [dict filter $labels script {dev entry} { expr {$dev in $left} }]
        # Not by Publish, which drops an ack once the connection is gone: the
        # wipe has to end then too (the request is answered with an error).
        $client pubsub publishItem $node \
            [j item -id current { j #as-is [deviceListToNode $p $left $labels] }] \
            {pubsub#access_model open} [mymethod OnWipeOwnList $p $left $off]
    }

    method OnWipeOwnList {p left off stanza} {
        set cond [errorCondition $stanza]
        # A list node already gone takes no one off.
        set outcome [expr {$cond eq "" ? "removed"
            : $cond eq "item-not-found" ? "absent" : $cond}]
        if {$outcome ne $cond && $p in $::xmpp::client::omemo::PROFILES && [$omemo IdentityLoaded]} {
            # What the server holds now, as OnDevicelistPublished records it.
            $omemo OwnListIs $p $left
        }
        if {$outcome eq $cond} {
            jlog warn "OMEMO wiping our $p device list: $cond"
        }
        foreach d $off { dict set Wipe results [list $d $p] list $outcome }
        $self WipeOpDone
    }

    method WipeOwnBundles {p devices v2items} {
        if {![llength $devices]} return
        if {$p eq "legacy"} {
            foreach d $devices {
                dict incr Wipe pending
                $client iq request -type set -payload \
                    [nodeDelete [bundlesNode legacy $d]] -command [mymethod OnWipeOwnBundle $p [list $d]]
            }
            return
        }
        set node [bundlesNode v2]
        if {[llength [lmap id $v2items { if {$id in $devices} continue; set id }]] == 0} {
            # Nothing would be left on the :2 bundles node: delete it.
            dict incr Wipe pending
            $client iq request -type set -payload \
                [nodeDelete $node] \
                -command [mymethod OnWipeOwnBundle $p $devices]
            return
        }
        foreach d $devices {
            dict incr Wipe pending
            $client iq request -type set -payload [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
                j retract -node $node -notify true { j item -id $d }
            }] -command [mymethod OnWipeOwnBundle $p [list $d]]
        }
    }

    method OnWipeOwnBundle {p devices stanza} {
        set cond [errorCondition $stanza]
        set outcome [expr {$cond eq "" ? "removed"
            : $cond eq "item-not-found" ? "absent" : $cond}]
        if {$outcome eq $cond} {
            jlog warn "OMEMO wiping our $p bundle of [join $devices {, }]: $cond"
        }
        foreach d $devices { dict set Wipe results [list $d $p] bundle $outcome }
        $self WipeOpDone
    }

    method WipeOpDone {} {
        if {![dict size $Wipe]} return
        dict incr Wipe pending -1
        if {[dict get $Wipe pending] <= 0} { $self FinishWipe }
    }

    # Every request answered: forget what went, renew this device's identity
    # when it was wiped under a profile it speaks, and answer.
    method FinishWipe {} {
        set accountJid [$omemo AccountJid]
        set w $Wipe
        set Wipe {}
        $omemo ByHand 0
        $omemo OffByHand
        set own [dict get $w own]
        set inv [dict get $w inv]
        set results [dict get $w results]
        set ok 1
        set renew 0
        # A device's publications under a profile are gone when neither
        # request came back with an error.
        set gone [dict create]
        dict for {key r} $results {
            lassign $key d p
            set clean [expr {[dict get $r list] in {removed absent}
                && [dict get $r bundle] in {removed absent}}]
            if {!$clean} { set ok 0; continue }
            dict lappend gone $d $p
        }
        # Devices of ours now on no list: told on the bus (omemo:<Wiped>),
        # for what else they published to go too.
        set offAll {}
        dict for {d ps} $gone {
            set listed 0
            foreach q {legacy v2} {
                if {$d in [dict getdef [dict get $w remaining] $q [dict get $inv lists $q]]} { set listed 1 }
            }
            if {!$listed} { lappend offAll $d }
        }
        if {[$omemo IdentityLoaded]} {
            dict for {d ps} $gone {
                if {$d == $own} {
                    foreach p $ps { if {$p in $::xmpp::client::omemo::PROFILES} { set renew 1 } }
                    continue
                }
                # Still on our other profile's list: only this profile's state
                # goes. On none: the device is forgotten.
                set listed 0
                foreach q {legacy v2} {
                    set now [dict getdef [dict get $w remaining] $q [dict get $inv lists $q]]
                    if {$d in $now} { set listed 1 }
                }
                if {$listed} {
                    foreach p $ps { $omemo ForgetDevice $accountJid $d $p }
                } else {
                    $omemo ForgetDevice $accountJid $d
                }
                foreach p $ps { $omemo OwnGoneDone [list $d $p] }
            }
        }
        if {$renew} {
            # None of the ids our publications hold, the old device's
            # included.
            set taken [list $own]
            foreach q {legacy v2} {
                lappend taken {*}[dict get $inv lists $q] {*}[dict get $inv bundles $q]
            }
            $omemo RenewIdentity [lsort -unique -integer $taken] [dict get $w remaining]
        }
        # This device was to go and did not: a list read meanwhile went out
        # without it (Wiped), or its publish came through unanswered. Read
        # again, a list that lacks it is put right (ApplyDevicelist).
        if {!$renew && [$omemo Online] && [$omemo IdentityLoaded]} {
            foreach p $::xmpp::client::omemo::PROFILES {
                if {[dict exists $results [list $own $p]]} { $omemo FetchDevicelist $accountJid $p }
            }
        }
        if {[$omemo IdentityLoaded]} { $omemo EmitTrustList $accountJid }
        if {[llength $offAll]} { $client bus publish omemo:<Wiped> -devices $offAll }
        set rows [list]
        foreach key [lsort -index 0 -integer [dict keys $results]] {
            lassign $key d p
            lappend rows [dict create device $d profile $p this [expr {$d == $own}] \
                {*}[dict get $results $key]]
        }
        answer [dict get $w cb] [dict create ok $ok renewed $renew \
            device [$omemo DeviceId] results $rows]
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_wipe { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
