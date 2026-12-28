if 0 {
    tacky_omemo_lists - device lists, read, heard and kept: the OMEMO
    module's part `lists`.

    A JID's list under a profile is known (ListKnown), maybe empty, or not
    known yet: the two are never one answer, since a peer of whom nothing is
    known is waited for and one with an empty list has no OMEMO. A list
    comes by a read (FetchDevicelist, one for all who wait) or a +notify
    (OnDevicelistEvent), is stored by ApplyDevicelist, and what follows is
    the module's (ListApplied). Our own is also what a publish of ours put
    up (OwnListIs), counted against what others put there (OwnListCount).
    A new device reads ours first, for an id that is free.

    The checks it keeps: a +notify counts only from whom we know
    (DevicelistFrom) and an event with no list in it is no empty list; ids
    are bounded and read one way (ParseDevicelist); a label counts when
    signed by the device (DeviceLabel); a server that does not answer for a
    domain is not asked for each of its JIDs (DomainDown).
}

tacky::type tacky_omemo_lists {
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
        tacky::clock after cancel $NewDeviceRetry
        $self DropSendWaits
        $self DropLaterReads
        $self DropFirstAsks
    }

    # {jid profile} -> devices, as last applied. A key present is a list
    # known, an empty one included (no node, or a settled refusal).
    variable Lists {}
    # {jid profile} -> the clock-ms a peer's list was recorded empty from a
    # refusal other than item-not-found (RequirePeerDevices asks for it again
    # after LIST_REFUSED_RECHECK_MS); any list applied since takes it off.
    variable ListRefused {}
    # {jid profile} -> clock-ms a peer's list was recorded empty from a read
    # that found no list at all (no node, or a settled refusal): an account
    # that never signed in yet reads so, and its first device lists itself
    # minutes later. Not taken for long: the contact's first presence with
    # OMEMO caps, or a subscription become mutual, has it read again
    # (RereadAbsent); any list applied takes it off.
    variable ListAbsent {}

    # {jid profile} -> how often its list was read this process: a list
    # read since a message came decides whether it names the device.
    variable ListReads {}
    # {jid profile} -> whether the list held is one that was read, and whole
    # (ApplyDevicelist).
    variable Whole {}
    # jid -> device -> {label L labelsig S} of its :2 list as last read or
    # published, unverified (DeviceLabel checks them).
    variable Labels {}
    # The list fetches in flight: {jid profile} -> callbacks.
    variable ListWaiters {}
    # {jid profile} -> the timer of the messages that wait for the read in
    # flight (AwaitListRead), "" once it ran out.
    variable SendWaits {}
    # jid -> {left N timers T}: a peer read as having no OMEMO whose lists are
    # read once more before the chat's first line goes in the clear
    # (AskBeforeClear), and jid -> 1: asked on this connection, or found to
    # need no asking.
    variable FirstAsks {}
    variable FirstAsked {}

    # {jid p} -> when a message last had its list read again
    # (LIST_REFETCH_MS). Kept across reconnects.
    variable InboundListAt {}
    # {jid p} -> the timer of a read that waits for that interval to end
    # (ListReadLater).
    variable LaterReads {}

    # A fresh identity waiting for our lists (OnReady): whether it is, profile
    # -> the devices of each list that answered, the timer and count of the
    # lists asked for again.
    variable AwaitingNewDevice 0
    variable NewDeviceLists {}
    variable NewDeviceRetry ""
    variable NewDeviceTries 0
    # The profiles whose list kept failing through every try: the identity
    # goes ahead without them, and is put on them once a fetch reads them.
    variable NewDeviceUnread {}
    # domain -> the clock-ms until which its JIDs' lists are not asked for
    # (DOMAIN_DOWN_ERRORS), and domain -> the JIDs there whose fetch was
    # answered remote-server-timeout; this connection's.
    variable DownDomains {}
    variable DownVotes {}

    # Profile -> counted up at each list of ours applied that is not one of
    # our publishes in flight, and profile -> the sorted lists we published
    # and the server has not acknowledged yet (OwnInFlight): a publish's ack
    # records what it sent as our list only when no other list came since
    # it went out (OnDevicelistPublished).
    variable OwnListSeq {}
    variable OwnInFlight {}
    # {jid profile} -> when the list was last applied (clock seconds), and
    # {jid device profile} -> 1: a message from a device that list does not
    # name had the list asked for again this connection (AskIfUnlisted).
    variable ListAt {}
    variable UnlistedAsked {}

    # Read our lists for a device that does not exist yet. Until both answer,
    # encrypt says NOT_READY, as before <Ready>; <SelfReady> wakes what it
    # held.
    method AwaitOwnListsForNewDevice {} {
        set accountJid [$omemo AccountJid]
        set AwaitingNewDevice 1
        set NewDeviceTries 0
        set NewDeviceLists [dict create]
        set NewDeviceUnread {}
        foreach p $::xmpp::client::omemo::PROFILES {
            $self FetchDevicelist $accountJid $p [mymethod OnOwnListForNewDevice]
        }
    }

    method OnOwnListForNewDevice {jid p devices known {final 0}} {
        set accountJid [$omemo AccountJid]
        if {!$AwaitingNewDevice || [$omemo IdentityLoaded]} return
        if {!$known} {
            if {!$final && $NewDeviceTries < $::xmpp::client::omemo::NEW_DEVICE_RETRIES} {
                # A passing failure: the list may be there, and an id cannot
                # be checked against it. Asked again, a while longer each
                # time.
                jlog warn "OMEMO own $p device list unavailable; the new device waits for it"
                if {$NewDeviceRetry eq ""} {
                    set NewDeviceRetry [tacky::clock after [expr {$::xmpp::client::omemo::NEW_DEVICE_RETRY_MS
                        << $NewDeviceTries}] [mymethod RetryOwnListsForNewDevice]]
                    incr NewDeviceTries
                }
                return
            }
            if {$final} {
                # A settled refusal: no list to merge with.
                jlog warn "OMEMO own $p device list cannot be read; the new device goes\
                    ahead without it"
                set devices {}
            } else {
                # Still nothing after every try: the identity is made, but
                # nothing is published under $p until a fetch reads the list,
                # which may name our other devices and would lose them.
                jlog warn "OMEMO own $p device list still unavailable after\
                    $NewDeviceTries more tries; the new device goes ahead, and is put\
                    on that list once it can be read"
                lappend NewDeviceUnread $p
            }
        }
        if {$p ni $NewDeviceUnread} { dict set NewDeviceLists $p $devices }
        foreach q $::xmpp::client::omemo::PROFILES {
            if {![dict exists $NewDeviceLists $q] && $q ni $NewDeviceUnread} return
        }
        set lists $NewDeviceLists
        set unread $NewDeviceUnread
        $self StopAwaitingNewDevice
        set taken [list]
        dict for {q devs} $lists { lappend taken {*}$devs }
        $omemo EnsureAccount [lsort -unique -integer $taken]
        # Now that there is a device: our bundles first and the lists after
        # (ListHeld), as XEP-0384 has a new device do, since a peer told by
        # the list's +notify fetches the bundle at once. A list not read yet
        # is applied by the fetch that reads it.
        $omemo PublishFirstBundles
        $omemo AnnounceIdentity
        foreach q $::xmpp::client::omemo::PROFILES {
            if {$q in $unread} {
                $self RetryDevicelist $accountJid $q
            } else {
                $self ApplyDevicelist $accountJid $q [dict get $lists $q]
            }
        }
        if {![llength $unread]} { $omemo ListsBehindBundles }
    }

    method StopAwaitingNewDevice {} {
        set AwaitingNewDevice 0
        set NewDeviceLists {}
        set NewDeviceUnread {}
        set NewDeviceTries 0
        tacky::clock after cancel $NewDeviceRetry
        set NewDeviceRetry ""
    }

    method RetryOwnListsForNewDevice {} {
        set accountJid [$omemo AccountJid]
        set NewDeviceRetry ""
        if {!$AwaitingNewDevice || [$omemo IdentityLoaded]} return
        foreach p $::xmpp::client::omemo::PROFILES {
            if {[dict exists $NewDeviceLists $p]} continue
            $self FetchDevicelist $accountJid $p [mymethod OnOwnListForNewDevice]
        }
    }

    # Fetch a device list, one request for concurrent askers; each $cb runs as
    #   {*}$cb $jid $profile $devices $known $final
    # $known 0 when nothing was recorded (a missing node is recorded, as
    # empty), $final 1 for the server's settled answer (listErrorIsFinal).
    method FetchDevicelist {jid p {cb ""}} {
        set key [list $jid $p]
        if {[dict exists $ListWaiters $key]} {
            dict lappend ListWaiters $key $cb
            return
        }
        # A retry waiting for this list is this fetch.
        $omemo RetryNow ListRetries $key
        if {[$self DomainDown $jid]} {
            jlog debug "OMEMO $p device list of $jid: its domain did not answer lately; not asked"
            $omemo RetryDone ListRetries $key
            notify [list $cb] $jid $p {} 0 0
            return
        }
        dict set ListWaiters $key [list $cb]
        $omemo PepGet $jid [itemsQuery [devicesNode $p]] \
            [mymethod OnFetchedDevicelist [$omemo Generation] $jid $p]
    }

    # Whether $jid's domain answered a list fetch with DOMAIN_DOWN_ERRORS
    # within DOMAIN_DOWN_MS; never for our own account.
    method DomainDown {jid} {
        set accountJid [$omemo AccountJid]
        if {$jid eq $accountJid || [catch {jid domain $jid} domain]} { return 0 }
        if {[$self OwnDomain $domain]} { return 0 }
        if {![dict exists $DownDomains $domain]} { return 0 }
        if {[dict get $DownDomains $domain] > [tacky::clock milliseconds]} { return 1 }
        dict unset DownDomains $domain
        return 0
    }

    # Whether $domain is our own account's (never voted down: what fails
    # there is our server or our connection, not a peer's domain).
    method OwnDomain {domain} {
        set accountJid [$omemo AccountJid]
        expr {![catch {jid domain $accountJid} own] && [jid norm $domain] eq [jid norm $own]}
    }

    # A list fetch of $jid at $domain failed with a DOMAIN_DOWN_ERRORS
    # condition: a vote, or part of the latest one when within
    # DOMAIN_VOTE_BURST_MS of its first failure; two live votes naming two
    # JIDs or more mark the domain. DownVotes: domain -> {{firstMs jids} ...}.
    method DownVote {domain jid cond} {
        set now [tacky::clock milliseconds]
        set votes [lmap v [dict getdef $DownVotes $domain {}] {
            if {$now - [lindex $v 0] > $::xmpp::client::omemo::DOMAIN_DOWN_MS} continue
            set v
        }]
        if {[llength $votes]
                && $now - [lindex $votes end 0] < $::xmpp::client::omemo::DOMAIN_VOTE_BURST_MS} {
            set last [lindex $votes end]
            if {$jid ni [lindex $last 1]} { lset votes end 1 [linsert [lindex $last 1] end $jid] }
        } else {
            lappend votes [list $now [list $jid]]
        }
        set jids [lsort -unique [concat {*}[lmap v $votes { lindex $v 1 }]]]
        if {[llength $votes] < 2 || [llength $jids] < 2} {
            dict set DownVotes $domain $votes
            return
        }
        dict set DownDomains $domain [expr {$now + $::xmpp::client::omemo::DOMAIN_DOWN_MS}]
        dict unset DownVotes $domain
        jlog inform "OMEMO $domain did not answer ($cond); its JIDs' device\
            lists are not asked for in the next\
            [expr {$::xmpp::client::omemo::DOMAIN_DOWN_MS / 60000}] minutes"
    }

    # Something of $domain answered: its votes and its mark go.
    method DomainAnswered {domain} {
        dict unset DownVotes $domain
        dict unset DownDomains $domain
    }

    method OnFetchedDevicelist {gen jid p stanza} {
        set accountJid [$omemo AccountJid]
        if {[$omemo Stale $gen "$p device list of $jid"]} return
        set key [list $jid $p]
        set waiters [dict getdef $ListWaiters $key {}]
        dict unset ListWaiters $key
        # The messages that waited for this read (AwaitListRead) wait no
        # more, whatever it says: a later read is another wait.
        set waited [dict exists $SendWaits $key]
        if {$waited} {
            tacky::clock after cancel [dict get $SendWaits $key]
            dict unset SendWaits $key
        }
        if {[xsearch $stanza -get @type] eq "error"} {
            # item-not-found means no OMEMO under this profile, and for a peer
            # so does any settled answer: recorded empty, so the send is
            # decided rather than held. A passing failure is no answer: the
            # list stays unknown, the send waits, and it is asked for again.
            # Our own list is recorded only on item-not-found, since empty it
            # would be republished with this device alone; while a fresh
            # identity waits for it, its own retries run
            # (OnOwnListForNewDevice).
            set noNode [expr {[llength [xsearch $stanza error item-not-found]] > 0}]
            set final [listErrorIsFinal $stanza]
            set cond [errorCondition $stanza]
            if {$jid ne $accountJid && ![catch {jid domain $jid} domain]
                    && ![$self OwnDomain $domain]} {
                if {$cond in $::xmpp::client::omemo::DOMAIN_DOWN_ERRORS} {
                    $self DownVote $domain $jid $cond
                } else {
                    # The domain answered, if only to refuse.
                    $self DomainAnswered $domain
                }
            }
            set known [expr {$noNode || ($jid ne $accountJid && $final)}]
            jlog debug "OMEMO $p device list of $jid: error\
                ([xsearch $stanza error * -gather tag])[expr {$noNode ? ", no node" : ""}]"
            if {$known} {
                $omemo RetryDone ListRetries $key
                $self ApplyDevicelist $jid $p {}
                if {!$noNode && $jid ne $accountJid} {
                    dict set ListRefused $key [tacky::clock milliseconds]
                }
                if {$jid ne $accountJid} {
                    dict set ListAbsent $key [tacky::clock milliseconds]
                }
            } elseif {[$self DomainDown $jid]} {
                $omemo RetryDone ListRetries $key
            } elseif {$jid ne $accountJid || !$AwaitingNewDevice} {
                $self RetryDevicelist $jid $p
            }
            # A send to it waits: the host may say for what (unknown_lists).
            if {!$known && $jid ne $accountJid} { $omemo RefreshChatState $jid }
            # A list that came told them (ListApplied); a read that failed
            # does here.
            if {$waited && !$known} { $client bus publish omemo:<DevicelistResolved> -jid $jid }
            notify $waiters $jid $p {} $known $final
            return
        }
        $omemo RetryDone ListRetries $key
        if {$jid ne $accountJid && ![catch {jid domain $jid} domain]} {
            $self DomainAnswered $domain
        }
        set devices [$self ParseDevicelist $stanza $p found whole]
        jlog debug "OMEMO $p device list of $jid: [llength $devices] device(s) = $devices"
        $self ApplyDevicelist $jid $p $devices $whole
        notify $waiters $jid $p $devices 1 1
    }

    # A list whose fetch failed for a passing reason, asked for again: a
    # peer's LIST_RETRIES times, ours for as long as the connection lasts.
    method RetryDevicelist {jid p} {
        set accountJid [$omemo AccountJid]
        set key [list $jid $p]
        set own [expr {$jid eq $accountJid}]
        if {![$omemo Retry ListRetries $key $::xmpp::client::omemo::LIST_RETRY_MS \
                [expr {$own ? "" : $::xmpp::client::omemo::LIST_RETRIES}] \
                [expr {$own ? $::xmpp::client::omemo::OWN_LIST_RETRY_MAX_MS : ""}] \
                [mymethod FetchDevicelist $jid $p]]} {
            jlog warn "OMEMO $p device list of $jid unavailable after\
                [$omemo RetryTries ListRetries $key] tries; asked for again at the next send"
        }
    }

    # A device list's +notify. One that carries no list (a retraction, a
    # purge, an item without its payload) is not an empty list, which would
    # mark a peer's devices inactive or republish ours with this device alone:
    # the node is read instead.
    method OnDevicelistEvent {p stanza} {
        set accountJid [$omemo AccountJid]
        set from [xsearch $stanza -get @from]
        set jid [$omemo SenderOf $from]
        # A device list is an account's: one from a service (no localpart,
        # such as a pubsub component) would have us fetch a bundle per device
        # from something that has none.
        if {$jid ne $accountJid && ([catch {jid username $jid} local] || $local eq "")} {
            jlog debug "OMEMO $p device list +notify from $jid ignored: not an account"
            return
        }
        set devices [$self ParseDevicelist $stanza $p found whole]
        if {!$found} {
            # A configuration change says nothing of the items.
            if {[llength [xsearch $stanza event configuration]]} return
            jlog debug "OMEMO $p device list +notify from $jid carries no list; fetching it"
            $self FetchDevicelist $jid $p
            return
        }
        jlog debug "OMEMO $p device list +notify from $jid: [llength $devices] device(s) = $devices"
        $self ApplyDevicelist $jid $p $devices $whole
    }

    # Whether a device list +notify from $jid (a bare JID, not our own:
    # pubsub takes those) is taken: from a
    # roster contact with a subscription or a transport's user (the stranger
    # rule's own, message.tcl StrangerBlocked), a member of a room of ours,
    # or a JID whose list we asked for this connection. From anyone else
    # it is dropped before anything is fetched: a stranger's list would have
    # us ask its server for a bundle per id from our full JID, and keep a
    # row per bundle for a JID the user never talked to.
    method DevicelistFrom {jid} {
        if {![catch {$client roster subscription -jid $jid} sub] && $sub in {to from both}} { return 1 }
        if {![catch {$client roster transportUser $jid} tu] && $tu eq "1"} { return 1 }
        if {[$omemo RoomPeer $jid]} { return 1 }
        foreach p $::xmpp::client::omemo::PROFILES {
            if {[$self ListKnown $jid $p]} { return 1 }
        }
        # Someone this account wrote to, whom the stranger rule admits
        # (message.tcl IsStranger: messagestore hasOwn).
        if {![catch {$client message messagestore hasOwn [jid norm [jid bare $jid]]} wrote]
                && $wrote} { return 1 }
        return 0
    }

    # The device ids of a fetched or pushed list stanza, empty when there is
    # none or it does not parse; $foundVar says whether it held a list at
    # all, $wholeVar whether every id of it is among them.
    # A :2 list's labels are kept for the JID, unverified (DeviceLabel checks
    # them).
    method ParseDevicelist {stanza p {foundVar ""} {wholeVar ""}} {
        if {$foundVar ne ""} { upvar 1 $foundVar found }
        if {$wholeVar ne ""} { upvar 1 $wholeVar whole }
        set found 0
        set whole 0
        set node [listElementOf $stanza $p]
        if {$node eq ""} { return [list] }
        set found 1
        set skipped [list]
        set labels [dict create]
        if {[catch {deviceListFromNode $node skipped labels} devices]} {
            jlog warn "OMEMO $p device list unreadable: $devices" -stanza $stanza
            return [list]
        }
        if {[llength $skipped]} {
            jlog warn "OMEMO $p device list from [xsearch $stanza -get @from]:\
                ignoring unusable device id(s) ([join $skipped {, }])"
        }
        set sender [$omemo SenderOf [xsearch $stanza -get @from]]
        set max [expr {$sender eq [$omemo AccountJid] ? $::xmpp::client::omemo::MAX_OWN_LIST_DEVICES
            : $::xmpp::client::omemo::MAX_LIST_DEVICES}]
        set whole [expr {[llength $devices] <= $max && ![llength $skipped]}]
        if {[llength $devices] > $max} {
            jlog warn "OMEMO $p device list from [xsearch $stanza -get @from]:\
                [llength $devices] device ids, the first $max taken"
            set devices [lrange $devices 0 $max-1]
            set labels [dict filter $labels script {id _} { expr {$id in $devices} }]
        }
        if {[prof $p labels]} {
            dict set Labels $sender $labels
        }
        return $devices
    }

    # Record a list and react: republish ours when this device is missing from
    # it, tell the senders a peer's list is known, and fetch the bundles of
    # devices without a session that we have not seen yet (WarmBundles). A device off the list keeps its row and
    # trust, and comes back as it was. $whole: the list as its owner's server
    # gave it, whole (ListWhole); not an answer that stands for an empty one.
    method ApplyDevicelist {jid p devices {whole 0}} {
        set accountJid [$omemo AccountJid]
        if {![$omemo IdentityLoaded]} return
        # The chat's state before, to tell the host when the list changed it.
        set before [expr {$jid eq $accountJid ? "" : [$omemo ChatState $jid]}]
        set key [list $jid $p]
        set changed [expr {![$self ListKnown {*}$key]
            || [lsort -integer [$self ListOf {*}$key]] ne [lsort -integer $devices]}]
        dict set Lists $key $devices
        $omemo Changed
        dict incr ListReads $key
        dict set Whole $key $whole
        dict set ListAt $key [tacky::clock seconds]
        dict unset ListRefused $key
        dict unset ListAbsent $key
        if {$jid eq $accountJid} {
            # The +notify of a publish of ours still in flight is that
            # publish, not a list that came after it.
            set sorted [lsort -integer $devices]
            set flying [dict getdef $OwnInFlight $p {}]
            if {$sorted ni $flying} {
                dict incr OwnListSeq $p
                # Another device's list while a retire's is out: ours may be
                # written over it (RetireCame).
                $omemo RetireCame $p $devices
            }
        }
        # The answer the first line waited for, before it is woken by it.
        if {[llength $devices]} { $self FirstAskEnds $jid }
        $omemo ListApplied $jid $p $devices $changed $before
    }

    # Whether $jid's device $dev needs no warm-up under $p: its key pinned,
    # and shown to speak $p (a bundle verified or a message decrypted under
    # it: its row's proven), under :2 with the key OMEMO 2 gave (key_v2,
    # which its label is checked under). A device known under 0.3 alone that
    # lists itself under :2 is fetched once under :2.
    method Known {jid dev p} {
        set row [$omemo Row $jid $dev]
        if {$row eq "" || [dict get $row key] eq ""} { return 0 }
        if {$p ni [dict get $row proven]} { return 0 }
        expr {$p ne "v2" || [dict getdef $row key_v2 ""] ne ""}
    }

    # The labels our :2 list goes out with: every other device's as published,
    # and ours, signed with our identity key (XEP-0384: Sig(IK, label)) when
    # we have one and are on the list.
    method ListLabels {devices} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set labels [dict filter [dict getdef $Labels $accountJid {}] script {dev entry} {
            expr {$dev in $devices}
        }]
        dict unset labels $Device
        set mine [$omemo OwnLabel]
        # The ratchet refuses to sign 32 bytes, or 33 beginning 0x05 (what
        # looks like a key): such a label goes out unnamed.
        if {[$omemo IdentityLoaded] && $mine ne "" && $Device in $devices
                && ![catch {tacky::omemo::ratchet store sign [$omemo RatchetStore] \
                    [encoding convertto utf-8 $mine] -profile v2} sig]} {
            dict set labels $Device [dict create label $mine labelsig [binary encode base64 $sig]]
        }
        return $labels
    }

    # device_label -jid J -device D: ours is OwnLabel; another's is its :2
    # list's, verified (DeviceLabel).
    method device_label {args} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set jid [dict get $args -jid]
        set device [dict get $args -device]
        if {[$omemo IdentityLoaded] && $jid eq $accountJid && $device == $Device} {
            return [$omemo OwnLabel]
        }
        return [$self DeviceLabel $jid $device]
    }

    # The label $jid's :2 list gives $dev when its labelsig verifies under the
    # key OMEMO 2 gave for the device (key_v2), "" otherwise.
    method DeviceLabel {jid dev} {
        if {![$omemo IdentityLoaded]} { return "" }
        set entry [dict getdef [dict getdef $Labels $jid {}] $dev {}]
        set ik [dict getdef [$omemo Row $jid $dev] key_v2 ""]
        if {$entry eq "" || $ik eq "" || [dict get $entry labelsig] eq ""} { return "" }
        set label [dict get $entry label]
        if {[catch {
            set sig [binary decode base64 -strict [dict get $entry labelsig]]
            tacky::omemo::ratchet verify [binary decode hex $ik] \
                [encoding convertto utf-8 $label] $sig -profile v2
        } ok] || !$ok} {
            return ""
        }
        return $label
    }

    # XEP-0384 §6: a message from a device that is not on its sender's list
    # has the list read again, once a connection per device, unless it was
    # sent before the list was read (an archived message from a device that
    # has left the list since). A list of ours that missed a device we added
    # elsewhere is put right by that device's first message here.
    method AskIfUnlisted {jid dev p when} {
        set key [list $jid $p]
        if {![$self ListKnown {*}$key] || $dev in [$self ListOf {*}$key]} return
        set k [list $jid $dev $p]
        if {[dict exists $UnlistedAsked $k]} return
        if {$when > 0 && [dict exists $ListAt $key]
                && $when < [dict get $ListAt $key] - $::xmpp::client::omemo::UNLISTED_SLACK_S} return
        dict set UnlistedAsked $k 1
        jlog debug "OMEMO $jid/$dev ($p) wrote to us and is not on the list we hold; reading it again"
        $self FetchDevicelist $jid $p
    }

    # A device list read again for a message (DoDecrypt, HoldUnlisted):
    # joins a read on the wire, else asks unless a message had it read
    # LIST_REFETCH_MS ago or less, so a run of messages from devices the
    # list does not name is not a read per message.
    method InboundListFetch {jid p {cb ""}} {
        set key [list $jid $p]
        if {![dict exists $ListWaiters $key]} {
            set now [tacky::clock milliseconds]
            set last [dict getdef $InboundListAt $key ""]
            if {$last ne "" && $last <= $now && $now - $last < $::xmpp::client::omemo::LIST_REFETCH_MS} {
                jlog debug "OMEMO $p device list of $jid: read again for a message\
                    [expr {($now - $last) / 1000}] s ago; not asked"
                return
            }
            if {[dict size $InboundListAt] >= 512} {
                set InboundListAt [dict filter $InboundListAt script {k t} {
                    expr {$t <= $now && $now - $t < $::xmpp::client::omemo::LIST_REFETCH_MS}
                }]
            }
            dict set InboundListAt $key $now
        }
        $self FetchDevicelist $jid $p $cb
    }

    # A message waits for a reading of the list that begins after it came. One
    # asked for just before it, and answered already, is not that, and none is
    # asked while the interval lasts: it is asked at the end of it.
    method ListReadLater {jid p} {
        set key [list $jid $p]
        if {[dict exists $ListWaiters $key] || [dict exists $LaterReads $key]
                || ![dict exists $InboundListAt $key] || ![$omemo Online]} return
        set ms [expr {[dict get $InboundListAt $key] + $::xmpp::client::omemo::LIST_REFETCH_MS - [tacky::clock milliseconds]}]
        dict set LaterReads $key [tacky::clock after \
            [expr {min(max($ms, 1), $::xmpp::client::omemo::LIST_REFETCH_MS)}] [mymethod ListReadNow $jid $p]]
    }
    method ListReadNow {jid p} {
        dict unset LaterReads [list $jid $p]
        if {[$omemo Online]} { $self InboundListFetch $jid $p }
    }
    method DropLaterReads {} {
        dict for {- timer} $LaterReads { tacky::clock after cancel $timer }
        set LaterReads {}
    }

    # Whether $jid's $p list is known this connection, an empty one too:
    # never the same as its being empty.
    method ListKnown {jid p} { dict exists $Lists [list $jid $p] }
    # The devices on it. Empty for one not known too: where the two decide
    # differently ListKnown is asked first.
    method ListOf {jid p} { dict getdef $Lists [list $jid $p] {} }

    # Whether what is held was read as a list, every id of it: only then does
    # a device's absence say that its owner does not list it (strays.tcl).
    method ListWhole {jid p} {
        expr {[$self ListKnown $jid $p] && [dict getdef $Whole [list $jid $p] 0]}
    }

    # Our own $p list as the server holds it now, by the word of an answer
    # to a change or a reading of it that is not FetchDevicelist's.
    method OwnListIs {p devices} { dict set Lists [list [$omemo AccountJid] $p] $devices }
    # Not known any more, to be read before it is published again.
    method OwnListUnknown {p} { dict unset Lists [list [$omemo AccountJid] $p] }
    # How often another list of ours than our own publishes came under $p
    # (OwnListSeq); our publishes of it on their way, each its sorted ids:
    # one sent, one answered, all.
    method OwnListCount {p} { dict getdef $OwnListSeq $p 0 }
    method OwnFlight {p devices} { dict lappend OwnInFlight $p [lsort -integer $devices] }
    method OwnFlying {p} { dict getdef $OwnInFlight $p {} }
    method OwnLanded {p devices} {
        set flying [dict getdef $OwnInFlight $p {}]
        set at [lsearch -exact $flying [lsort -integer $devices]]
        if {$at >= 0} { dict set OwnInFlight $p [lreplace $flying $at $at] }
    }
    method LabelsOf {jid} { dict getdef $Labels $jid {} }
    method OwnLabelsAre {labels} { dict set Labels [$omemo AccountJid] $labels }

    # RequirePeerDevices for all the profiles $peer's chat may use, as a
    # message to it asks before it chooses one: for a caller that chooses the
    # profile itself (jinglefile JetKeys). Nothing without an identity, whose
    # lack the sending itself says.
    method RequireLists {peer} {
        if {![$omemo HaveExtension] || ![$omemo IdentityLoaded]} return
        set peer [jid bare $peer]
        $self RequirePeerDevices $peer [$omemo ModeProfiles $peer]
    }

    # Raises unless $chatJid's lists under $ps are all in and one names a
    # device: a list still unknown is fetched and holds the send
    # (TACKY_OMEMO_NOT_READY); a peer with none is TACKY_OMEMO_TERMINAL,
    # unless a list is empty by a refusal older than LIST_REFUSED_RECHECK_MS
    # or by a read older than LIST_EMPTY_RECHECK_MS, which is asked for
    # again and holds the send.
    method RequirePeerDevices {chatJid ps} {
        set unknown [list]
        set any 0
        foreach p $ps {
            if {![$self ListKnown $chatJid $p]} {
                lappend unknown $p
                $self FetchDevicelist $chatJid $p
            } elseif {[llength [$self ListOf $chatJid $p]]} {
                set any 1
            }
        }
        if {[llength $unknown]} {
            $omemo WatchChatState $chatJid
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "device list fetch in flight for $chatJid ($unknown)"
        }
        if {!$any && [$self AskingFirst $chatJid]} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "device lists of $chatJid asked for once more"
        }
        if {!$any} {
            set again [list]
            set now [tacky::clock milliseconds]
            foreach p $ps {
                set key [list $chatJid $p]
                if {[dict exists $ListWaiters $key]} {
                    lappend again $p
                } elseif {[dict exists $ListRefused $key]} {
                    if {$now - [dict get $ListRefused $key]
                            >= $::xmpp::client::omemo::LIST_REFUSED_RECHECK_MS} {
                        jlog debug "OMEMO $p device list of $chatJid: refused earlier; a send asks again"
                        lappend again $p
                        $self FetchDevicelist $chatJid $p
                    }
                } elseif {[dict exists $ListAt $key] && $now - 1000 * [dict get $ListAt $key]
                        >= $::xmpp::client::omemo::LIST_EMPTY_RECHECK_MS} {
                    jlog debug "OMEMO $p device list of $chatJid: read empty earlier; a send asks again"
                    lappend again $p
                    $self FetchDevicelist $chatJid $p
                }
            }
            if {[llength $again]} {
                return -code error -errorcode TACKY_OMEMO_NOT_READY \
                    "device list fetched again for $chatJid ($again)"
            }
            return -code error -errorcode TACKY_OMEMO_TERMINAL \
                "no devices on $chatJid's [join $ps { or }] device lists"
        }
    }

    # Raises TACKY_OMEMO_NOT_READY while a list of $jid held under $ps is
    # being read again (a chat just opened: prepare_chat): the read may name
    # a device the list held does not, and a message sent before its answer
    # would carry no key for it. LIST_SEND_WAIT_MS at most for one read. The
    # message is tried again at <DevicelistResolved>, told by the list that
    # comes (ListApplied), or here by a read that failed or is slow. A note
    # to ourselves waits for nothing: our own lists have rules of their own
    # (PlanWith); so has a peer none of whose lists held names a device
    # (RequirePeerDevices).
    method AwaitListRead {jid ps} {
        if {$jid eq [$omemo AccountJid]} return
        if {![llength [concat {*}[lmap p $ps { $self ListOf $jid $p }]]]} return
        set waits [list]
        foreach p $ps {
            set key [list $jid $p]
            if {![$self ListKnown $jid $p] || ![dict exists $ListWaiters $key]} continue
            if {![dict exists $SendWaits $key]} {
                dict set SendWaits $key [tacky::clock after $::xmpp::client::omemo::LIST_SEND_WAIT_MS \
                    [mymethod SendWaitOver $jid $p]]
            }
            if {[dict get $SendWaits $key] ne ""} { lappend waits $p }
        }
        if {[llength $waits]} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "device list being read again for $jid ($waits)"
        }
    }

    method SendWaitOver {jid p} {
        dict set SendWaits [list $jid $p] ""
        jlog debug "OMEMO $p device list of $jid: the read is slow; messages go by the list held"
        $client bus publish omemo:<DevicelistResolved> -jid $jid
    }

    method DropSendWaits {} {
        dict for {- timer} $SendWaits { tacky::clock after cancel $timer }
        set SendWaits {}
    }

    # Before the first line of ours in the chat with $jid goes in the clear
    # for one reason alone, that his lists were read and name no device
    # (PeerSupport `no`, and no switch of the user's), they are read once
    # more, FIRST_ASK_GAP_MS from now: an account that has just signed in for
    # the first time has no list for some seconds. Until both have answered, a list names a device, or
    # LIST_SEND_WAIT_MS are over, PeerSupport is `unknown`, so what is written
    # waits as for a list never read; then it goes by the lists as they are,
    # none meaning in the clear, as before.
    #
    # Asked once a connection, and not where a line of ours went out before
    # (the store's word, kept). Never of a room or its occupant, a JID with no
    # account's name in it, a gateway's user or ourselves. 1 while the
    # question is open; never answered within this call, its caller's row may
    # not be stored yet.
    method AskBeforeClear {jid} {
        if {[$self AskingFirst $jid]} { return 1 }
        if {[dict exists $FirstAsked $jid] || [string first @ $jid] < 1 || [string first / $jid] >= 0
                || $jid eq [$omemo AccountJid] || [$omemo IsRoom $jid]
                || ![$omemo DefaultPlaintext $jid]} { return 0 }
        dict set FirstAsked $jid 1
        if {(![catch {$client roster transportUser $jid} tu] && $tu)
                || [$client message messagestore wentOut $jid]} { return 0 }
        jlog debug "OMEMO $jid was read as having no device; asked once more before the first line goes in the clear"
        set before [$omemo ChatState $jid]
        dict set FirstAsks $jid [dict create left [llength $::xmpp::client::omemo::PROFILES] timers [list \
            [tacky::clock after $::xmpp::client::omemo::FIRST_ASK_GAP_MS [mymethod AskFirst $jid]] \
            [tacky::clock after $::xmpp::client::omemo::LIST_SEND_WAIT_MS [mymethod FirstAskOver $jid]]]]
        $omemo TellChatChange $jid $before
        return 1
    }
    method AskingFirst {jid} { dict exists $FirstAsks $jid }

    method AskFirst {jid} {
        foreach p $::xmpp::client::omemo::PROFILES {
            $self FetchDevicelist $jid $p [mymethod FirstAskAnswered]
        }
    }

    method FirstAskAnswered {jid p devices known {final 0}} {
        if {![$self AskingFirst $jid]} return
        dict update FirstAsks $jid ask { dict incr ask left -1 }
        if {[dict get $FirstAsks $jid left] <= 0} { $self FirstAskOver $jid }
    }

    # The question is over: the host is told what the chat is now, and what
    # waited goes.
    method FirstAskOver {jid} {
        if {![$self AskingFirst $jid]} return
        set before [$omemo ChatState $jid]
        $self FirstAskEnds $jid
        $omemo TellChatChange $jid $before
        $client bus publish omemo:<DevicelistResolved> -jid $jid
    }

    method FirstAskEnds {jid} {
        foreach timer [dict getdef $FirstAsks $jid timers {}] { tacky::clock after cancel $timer }
        dict unset FirstAsks $jid
    }

    method DropFirstAsks {} {
        foreach jid [dict keys $FirstAsks] { $self FirstAskEnds $jid }
        set FirstAsked {}
    }

    # A list read as absent (ListAbsent) is read again once the contact
    # shows it has OMEMO now: its first presence whose caps carry a device
    # list's +notify (resolved now, or once they are: OnCapsForAbsent), or a
    # subscription become mutual (both). Once per absent read.
    method RereadAbsent {jid {why ""}} {
        foreach p $::xmpp::client::omemo::PROFILES {
            set key [list $jid $p]
            if {![dict exists $ListAbsent $key]} continue
            if {$why eq "caps"
                    && ([catch {$client caps peerHas $jid [list [devicesNode $p]+notify]} has] || ![string is true -strict $has])} continue
            dict unset ListAbsent $key
            jlog debug "OMEMO $p device list of $jid was read absent; reading it again ($why)"
            $self FetchDevicelist $jid $p
        }
    }

    method HasAbsent {jid} {
        foreach p $::xmpp::client::omemo::PROFILES {
            if {[dict exists $ListAbsent [list $jid $p]]} { return 1 }
        }
        return 0
    }

    # <Presence> STANZA: an available one from a contact whose list was read
    # absent has its caps looked at after the presence module took it.
    method OnPresenceForAbsent {stanza} {
        set accountJid [$omemo AccountJid]
        if {![dict size $ListAbsent]} return
        if {[xsearch $stanza -get @type] ne ""} return
        set from [xsearch $stanza -get @from]
        if {$from eq "" || ![jid valid $from]} return
        set jid [$omemo SenderOf $from]
        if {$jid eq $accountJid || ![$self HasAbsent $jid]} return
        tacky::clock after 0 [mymethod RereadAbsent $jid caps]
    }

    method OnCapsForAbsent {args} {
        if {![dict size $ListAbsent]} return
        set from [dict getdef $args -jid ""]
        if {$from eq "" || ![jid valid $from]} return
        set jid [$omemo SenderOf $from]
        if {[$self HasAbsent $jid]} { $self RereadAbsent $jid caps }
    }

    method OnRosterForAbsent {args} {
        if {![dict size $ListAbsent]} return
        if {[dict getdef $args -action ""] ni {add update}} return
        set jid [dict getdef $args -jid ""]
        if {$jid eq "" || ![jid valid $jid]} return
        set jid [jid norm [jid bare $jid]]
        if {![$self HasAbsent $jid]} return
        if {[catch {$client roster subscription -jid $jid} sub] || $sub ne "both"} return
        $self RereadAbsent $jid mutual
    }

    # The versions the chat with $peerJid may be written in whose device list
    # of the peer is not known this connection: not read yet, or its read
    # failed for a passing reason and is tried again. A send waits for each
    # (RequirePeerDevices).
    method UnknownLists {peerJid} {
        set accountJid [$omemo AccountJid]
        if {![$omemo HaveExtension] || [catch {jid bare $peerJid} bare] || $bare eq $accountJid} { return {} }
        lmap p [$omemo ModeProfiles $bare] {
            if {[$self ListKnown $bare $p]} continue
            set p
        }
    }

    # The profiles whose list of $jid names $dev.
    method ListedProfiles {jid dev} {
        set out {}
        foreach p $::xmpp::client::omemo::PROFILES {
            if {$dev in [$self ListOf $jid $p]} { lappend out $p }
        }
        return $out
    }

    # Whether $dev may be a device of ours: one of our lists names it, or
    # none of them is in yet this connection (pte_seal: an item signed by a
    # device whose key has not come is not read yet rather than refused).
    method mayBeOwn {dev} {
        set accountJid [$omemo AccountJid]
        if {[llength [$self ListedProfiles $accountJid $dev]]} { return 1 }
        foreach p $::xmpp::client::omemo::PROFILES {
            if {[$self ListKnown $accountJid $p]} { return 0 }
        }
        return 1
    }
    # Whether our own lists are awaited for a new identity's id.
    method AwaitingDevice {} { return $AwaitingNewDevice }

    # How often $jid's $p list was read this process.
    method ListReadsOf {jid p} { dict getdef $ListReads [list $jid $p] 0 }

    # Whether $jid's $p list is being read.
    method ListComing {jid p} { dict exists $ListWaiters [list $jid $p] }

    # Whether a list of one of JIDS (a dict by JID) is on its way.
    method ListsComing {jids} {
        dict for {key cbs} $ListWaiters {
            if {[dict exists $jids [lindex $key 0]]} { return 1 }
        }
        return 0
    }

    # The connection is gone, and every list with it. How often each was
    # read, and when a message last had one read, live on.
    method down {} {
        $self DropSendWaits
        $self DropLaterReads
        $self DropFirstAsks
        foreach v {Lists ListRefused ListAbsent Labels ListWaiters DownDomains DownVotes OwnInFlight ListAt UnlistedAsked} {
            set $v {}
        }
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_lists { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
