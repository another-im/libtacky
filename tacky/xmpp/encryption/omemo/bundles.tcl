if 0 {
    tacky_omemo_bundles - bundles, asked for, checked and pinned: the OMEMO
    module's part `bundles`.

    One request serves all who wait for a bundle (FetchBundle); eight are on
    the wire at once, an urgent one goes first, and one not answered in time
    has failed. What is on its way for a JID is told as it ends
    (ResolvedBundleFetch): omemo:<SessionReady>, omemo:<SelfReady>. Lists
    warm their devices' bundles up, held while the account's archive walk
    runs (WarmBundles, ReleaseWarm).

    The checks it keeps: a bundle counts only as signed by the key in it,
    and that key is the device's pin or is recorded as another one, never
    taken over it (SetBundle); a compromised device gives none; one refused
    is remembered (KeepRefusal) and not asked for again at once.

    `down` drops all but the refusals at the connection's end, after
    CancelBundleTimers.
}

tacky::type tacky_omemo_bundles {
    option -client -readonly yes
    option -omemo -readonly yes

    variable client
    # The facade (omemo.tcl): everything of the module this part does not own.
    variable omemo
    # The account's store and its id there (module omemo, refused/ rows).
    variable store
    variable accountId

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set omemo $options(-omemo)
        set store [$client store]
        set accountId [$client account_id]
    }

    destructor {
        tacky::clock after cancel $WarmToken
        tacky::clock after cancel $KeyThenToken
    }

    # {jid device profile} -> {bundle B failed F used U at T}: the bundle
    # fetched this connection ("" while none), whether it could not be had
    # (sends leave the device out rather than wait), whether a session was
    # built from it (a heal wants a bundle fetched after the session broke),
    # and when it was fetched, clock-ms (a session is started from one no
    # older than BUNDLE_MAX_AGE_MS: BundleStale).
    variable Bundles {}
    # {jid device profile} -> why its bundle was last refused, and the pre-key
    # ids it was last read without: warned about once a run (WarnOnce), not at
    # every fetch.
    variable RefusedBundles {}
    # {jid device profile} -> {reason R at SECS}: the refusals kept in the
    # store (refused/ rows), read with the device rows.
    variable RefusedKept {}
    # jid -> RefusedKept's keys of that JID -> 1 (DropUnlistedRefusals),
    # written wherever RefusedKept is.
    variable RefusedOf {}
    variable SkippedPrekeys {}

    # Fetches in flight: {jid device profile} -> callbacks, and their
    # deadlines. A fetch waits in BundleQueue until it goes on the wire, and
    # has a deadline from then. BundlesOf: jid -> how many keys of
    # BundleWaiters are that JID's, so a finished fetch asks whether its JID
    # has another in flight without walking them all (ResolvedBundleFetch).
    variable BundleWaiters {}
    variable BundleTimers {}
    # Those of BundleTimers sent past the queue, which take none of its
    # places (FetchBundle `now`).
    variable NowFetches {}
    variable BundlesOf {}
    # The queue, front first: the urgent ones, the latest first, then the
    # others in the order asked. BundleUrgent is a stack of {key seq}, its
    # end the front; BundleUrgentAt key -> the seq of its live entry there
    # (an entry whose seq is not is stale, skipped at the pop); BundleQueue
    # key -> 1 the others, in order. A dict and a stack rather than one
    # list, which was searched at every duplicate fetch and every
    # completion, and copied at every urgent one.
    variable BundleQueue {}
    variable BundleUrgent {}
    variable BundleUrgentAt {}
    variable BundleSeq 0
    # The lists whose warm-up fetches wait for the account's catch-up
    # ({jid profile} -> 1), 1 once this catch-up has let them go, and the
    # timer that does when it is long (WarmBundles, ReleaseWarm).
    variable WarmHeld {}
    # WarmKeys: {jid device} -> what runs once its key is in (WarmKey), and
    # KeyThens those due at idle.
    variable WarmKeys {}
    variable KeyThens {}
    variable KeyThenToken ""
    variable WarmDue 0
    variable WarmToken ""
    # The deadline of each FetchOwnNode out: serial -> its timer.
    variable NodeFetches {}
    variable NodeSerial 0
    # serial -> {left N cmd CMD}: who waits for own devices' keys (OwnKeys).
    variable KeyAsks {}
    variable KeyAskSerial 0
    # 1 while FetchOwnNode's answer is taken, 2 once it changed our trust list.
    variable OwnListHold 0

    # {jid device profile} -> whether a peer device's bundle that could not be
    # had this connection failed a send's own fetch, after which sends give up
    # on it (RefetchForSend); and the ones a send is fetching again.
    variable BundleUnavailable {}
    variable SendRefetch {}
    # Those a call asked for again once (RefetchForCall), until they are had
    # or the next call (prepareDevice).
    variable CallRefetched {}

    method CancelBundleTimers {} {
        dict for {key tok} $BundleTimers { tacky::clock after cancel $tok }
        set BundleTimers [dict create]
        set NowFetches {}
        dict for {- tok} $NodeFetches { tacky::clock after cancel $tok }
        set NodeFetches {}
        $omemo DropRetries PeerGone
        $omemo DropRetries OwnNew
    }

    # Why bundles were refused, as the store keeps it.
    method LoadRefusals {} {
        set RefusedKept {}
        set RefusedOf {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE refused/] {
            if {![regexp {^refused/(v2|legacy)/(.+)/([0-9]+)$} $key -> p jid dev]} continue
            set v [encoding convertfrom utf-8 $value]
            if {[catch {dict get $v at}]} continue
            dict set RefusedKept [list $jid $dev $p] $v
            dict set RefusedOf $jid [list $jid $dev $p] 1
        }
    }

    # Fetch the bundles of the listed devices we have no session with and
    # have never seen, so the trust list has a fingerprint for a new device
    # before any message; not those the user refused. A peer's device whose
    # key we hold (Known) is not fetched: bundles are not kept across
    # connections, and refetching every contact's known devices at every
    # connect was most of a reconnect's traffic; a send fetches what it needs
    # (Plan's missing_bundles), so its first send to such a device waits a
    # round trip as for a new one. A peer's device on its :2 list is not
    # fetched under 0.3, since :2 is what it gets (a chat set to 0.3 fetches
    # it when it sends); our own are, under both. Our own known devices are
    # only checked to have a bundle still, once a day (CheckOwnBundles),
    # since a profile whose bundle is gone leaves that list (OwnBundleGone).
    #
    # Nothing waits for a warm-up, and the account's catch-up shares the
    # stream with it: on a server that answers one request at a time the
    # some 120 bundles of an account's sixty devices stood between the
    # archive's pages (Prosody, 14 s to the end of a catch-up that takes
    # two). So while the catch-up runs they wait for its end, WARM_HOLD_MS at most
    # (ReleaseWarm). What does need a key meanwhile asks for it by itself:
    # a send (Plan's missing_bundles), a message held for its sender's key
    # (KeyWait), an item one of our devices signed (OwnKeys).
    method WarmBundles {jid p devices} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        if {[$self WarmHolds]} {
            dict set WarmHeld [list $jid $p] 1
            return
        }
        set own [expr {$jid eq $accountJid}]
        set fetch {}
        set known {}
        foreach dev $devices {
            if {$jid eq $accountJid && $dev == $Device} continue
            if {[$omemo Session $jid $dev $p] ne ""} continue
            if {$p eq "legacy" && $jid ne $accountJid
                    && $dev in [$omemo ListOf $jid v2]} continue
            if {[$omemo trustOf $jid $dev] in {untrusted compromised}} continue
            if {!$own && [$omemo Known $jid $dev $p]} continue
            if {[$self RefusedRecently $jid $dev $p]} continue
            if {$own && [$omemo Known $jid $dev $p]} {
                lappend known $dev
                continue
            }
            lappend fetch $dev
        }
        if {$own && ![prof $p perDevice]} { set fetch [$self FetchOwnNode $p $fetch] }
        foreach dev $fetch { $self FetchBundle $jid $dev $p }
        if {[llength $known]} { $omemo CheckOwnBundles $p $known }
    }

    # The account's catch-up is over, or has run WARM_HOLD_MS: the warm-ups
    # it held go, our own devices' first. Our own keys are complete once
    # they are answered (WarmingOwn), which <SelfReady> tells. With the
    # stream down (a drop settles a catch-up too) they wait on for its
    # resume: asked now, they would pass their deadline and count as failed.
    method ReleaseWarm {} {
        set accountJid [$omemo AccountJid]
        tacky::clock after cancel $WarmToken
        set WarmToken ""
        if {![$omemo Online] || (![catch {$client conn state} state] && $state ne "connected")} return
        set WarmDue 1
        set held [dict keys $WarmHeld]
        set WarmHeld {}
        set own [lsearch -all -inline -exact -index 0 $held $accountJid]
        foreach key [concat $own [lsearch -all -inline -not -exact -index 0 $held $accountJid]] {
            lassign $key jid p
            $self WarmBundles $jid $p [$omemo ListOf {*}$key]
        }
        set keys $WarmKeys
        set WarmKeys {}
        dict for {k then} $keys {
            lassign $k jid dev
            if {[dict getdef [$omemo Row $jid $dev] key ""] ne ""} {
                # Come by itself meanwhile.
                $self OnFetchedKey {} $then $jid $dev "" 1
            } else {
                $self WarmKey $jid $dev $then
            }
        }
        if {[llength $own] && ![$self WarmingOwn]} { $client bus publish omemo:<SelfReady> }
    }

    # The key of $jid's device $dev, which nothing waits for (a Megolm device's
    # OMEMO binding, matrix BindingOf): a warm-up as WarmBundles' are, under
    # one profile, the other only when the first brings none. $then runs
    # once at idle after keys came, however many did. A device the user
    # refused before its key was in is asked for at once: the refusal is its
    # row's, and its Megolm device's, when the key is here.
    method WarmKey {jid dev then} {
        if {[$self WarmHolds] && [$omemo PendingChoice $jid $dev] eq ""} {
            dict set WarmKeys [list $jid $dev] $then
            return
        }
        set ps [$omemo ListedProfiles $jid $dev]
        if {![llength $ps]} { set ps $::xmpp::client::omemo::PROFILES }
        $self FetchKey $jid $dev $ps $then
    }

    method FetchKey {jid dev ps then} {
        set rest [lassign $ps p]
        $self FetchBundle $jid $dev $p [mymethod OnFetchedKey $rest $then]
    }

    method OnFetchedKey {rest then jid dev p ok} {
        if {!$ok} {
            if {[llength $rest]} { $self FetchKey $jid $dev $rest $then }
            return
        }
        if {$then eq ""} return
        if {$KeyThenToken eq ""} { set KeyThenToken [tacky::clock after idle [mymethod RunKeyThens]] }
        dict set KeyThens $then 1
    }

    method RunKeyThens {} {
        set KeyThenToken ""
        set thens [dict keys $KeyThens]
        set KeyThens {}
        foreach then $thens { catch {{*}$then} }
    }

    # $jid's device $dev is in a call with us, whose seal will want its key
    # (sealer encryptFor): asked for ahead, now when $jid's list is held, and
    # once more when its lists, which are read anew with its other devices'
    # keys behind them (prepare_chat), are in. No session is started: the
    # device's own may come first. Each call may ask once more for a key that
    # could not be had (RefetchForCall).
    method prepareDevice {jid dev} {
        dict unset CallRefetched [list $jid $dev legacy]
        set ask [mymethod AskDevice $jid $dev]
        $omemo prepare_chat -jid $jid -command $ask
        {*}$ask
    }
    method AskDevice {jid dev args} {
        set p legacy
        if {![$omemo IdentityLoaded] || $dev ni [$omemo ListOf $jid $p]
                || [$omemo trustOf $jid $dev] in {untrusted compromised}
                || [$omemo Session $jid $dev $p] ne "" || [$self BundleFailed $jid $dev $p]
                || [$self BundleOf $jid $dev $p] ne "" && ![$self BundleStale [list $jid $dev $p]]} return
        # With no place free it goes to the queue's end, not its head as a
        # seal's does: anybody's <propose/> comes here.
        $self FetchBundle $jid $dev $p {} [expr {[$self RoomNow $jid] ? "now" : 0}]
    }

    # Whether the warm-ups wait for the account's catch-up now.
    method WarmHolds {} {
        expr {[$omemo Walking] && !$WarmDue && $::xmpp::client::omemo::WARM_HOLD_MS > 0}
    }

    # Whether keys of our own devices are still to come this connection:
    # their fetches wait for the catch-up, or are out. <SelfReady> says when
    # they are in.
    method WarmingOwn {} {
        set accountJid [$omemo AccountJid]
        expr {[dict exists $BundlesOf $accountJid]
            || [lsearch -exact -index 0 [dict keys $WarmHeld] $accountJid] >= 0}
    }

    # A bundle refused (TakeBundle), kept so the next connects do not fetch
    # it again. A send to the device still fetches it (Plan, RefetchForSend).
    method KeepRefusal {jid dev p reason} {
        set k [list $jid $dev $p]
        if {[dict exists $RefusedKept $k]
                && [dict get $RefusedKept $k reason] eq $reason} return
        set v [dict create reason $reason at [tacky::clock seconds]]
        dict set RefusedKept $k $v
        dict set RefusedOf $jid $k 1
        $omemo PutText $::xmpp::client::omemo::MODULE refused/$p/$jid/$dev $v
    }

    method DropRefusal {jid dev p} {
        set k [list $jid $dev $p]
        if {![dict exists $RefusedKept $k]} return
        dict unset RefusedKept $k
        if {[dict exists $RefusedOf $jid $k]} {
            dict unset RefusedOf $jid $k
            if {![dict size [dict get $RefusedOf $jid]]} { dict unset RefusedOf $jid }
        }
        $omemo DeleteRows $::xmpp::client::omemo::MODULE [list refused/$p/$jid/$dev]
    }

    method RefusedRecently {jid dev p} {
        set k [list $jid $dev $p]
        if {![dict exists $RefusedKept $k]} { return 0 }
        expr {[tacky::clock seconds] - [dict get $RefusedKept $k at]
            < $::xmpp::client::omemo::REFUSED_RECHECK_S}
    }

    # The refusals kept for devices no longer on $jid's $p list go: a device
    # that comes back is fetched as a new one.
    method DropUnlistedRefusals {jid p devices} {
        foreach k [dict keys [dict getdef $RefusedOf $jid {}]] {
            lassign $k kj kd kp
            if {$kp eq $p && $kd ni $devices} { $self DropRefusal $kj $kd $kp }
        }
    }

    # Fetch a device's bundle and take it (SetBundle), one request for
    # concurrent askers; each $cb runs as
    #   {*}$cb $jid $device $profile $ok
    # $ok 0 when the device cannot be used this connection. At most
    # MAX_BUNDLE_FETCHES are on the wire. A queued fetch holds a send as one
    # on the wire does (ResolvedBundleFetch); $urgent 1 puts it at the head,
    # since a send waits on it, and `now` on the wire at once, past the
    # queue and its limit: the one key a call waits for (PlanDevice), which
    # eight that nobody answers would hold up for their whole deadline. Of
    # those MAX_NOW_FETCHES are out at once and one of a JID, or a caller
    # with many dead devices would have as many requests sent and hold up
    # everybody else's first message and call; one more waits at the head of
    # the queue, and is sent when it is asked for again with a place free (a
    # call does at every step).
    method FetchBundle {jid dev p {cb ""} {urgent 0}} {
        set key [list $jid $dev $p]
        if {[dict exists $BundleWaiters $key]} {
            dict lappend BundleWaiters $key $cb
            # Queued (not on the wire yet): an urgent ask moves it to the front.
            if {$urgent ne "0" && ([dict exists $BundleQueue $key] || [dict exists $BundleUrgentAt $key])} {
                if {$urgent eq "now" && [$self RoomNow $jid]} {
                    $self UnqueueBundle $key
                    $self SendNow $key
                } else {
                    $self QueueBundle $key 1
                }
            }
            return
        }
        dict set BundleWaiters $key [list $cb]
        dict incr BundlesOf $jid
        if {$urgent eq "now"} {
            if {[$self RoomNow $jid]} {
                $self SendNow $key
                return
            }
            set urgent 1
        }
        $self QueueBundle $key $urgent
        $self PumpBundleFetches
    }

    # The :2 bundles of our own $devices, asked for with one request: they
    # are the items of one node, of which the newest are taken, twice as many
    # as our list names (a device retired leaves its bundle there). A device
    # the answer leaves out, or all when there is no answer to go by, is
    # fetched by itself (FetchBundle's queue), whose answer alone says a
    # bundle is gone. Returns the devices left to fetch one by one from the
    # start: all of them, when too few to be worth it.
    method FetchOwnNode {p devices} {
        set accountJid [$omemo AccountJid]
        set asked {}
        foreach dev $devices {
            if {![dict exists $BundleWaiters [list $accountJid $dev $p]]} { lappend asked $dev }
        }
        if {[llength $asked] < $::xmpp::client::omemo::OWN_NODE_MIN} { return $devices }
        # Askers from here on wait for this answer.
        foreach dev $asked {
            dict set BundleWaiters [list $accountJid $dev $p] [list ""]
            dict incr BundlesOf $accountJid
        }
        set listed [if {[$omemo ListKnown $accountJid $p]} {$omemo ListOf $accountJid $p} else {list {*}$devices}]
        set n [expr {min(2 * [llength $listed],
            $::xmpp::client::omemo::OWN_NODE_MAX)}]
        set serial [incr NodeSerial]
        dict set NodeFetches $serial [tacky::clock after $::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS \
            [mymethod OnOwnNode [$omemo Generation] $serial $p $asked ""]]
        $omemo PepGet $accountJid [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
            j items -node [bundlesNode $p] -max_items $n
        }] [mymethod OnOwnNode [$omemo Generation] $serial $p $asked]
        return {}
    }

    # $stanza "" when the deadline came first.
    method OnOwnNode {gen serial p devices stanza} {
        set accountJid [$omemo AccountJid]
        if {![dict exists $NodeFetches $serial] || [$omemo Stale $gen "our $p bundles"]} return
        tacky::clock after cancel [dict get $NodeFetches $serial]
        dict unset NodeFetches $serial
        if {![$omemo IdentityLoaded]} return
        set left {}
        # One trust list for them all, not one of all devices per bundle.
        set OwnListHold 1
        foreach dev $devices {
            if {$stanza ne "" && [$self FindBundle $stanza $p $dev] ne ""} {
                # One that raises must keep neither the others from being
                # taken nor our trust list from being told ever after.
                if {[catch {$self OnFetchedBundle $gen $accountJid $dev $p $stanza} err]} {
                    jlog error "OMEMO bundle fetch $accountJid/$dev ($p): $err"
                }
            } else {
                lappend left $dev
            }
        }
        set told [expr {$OwnListHold == 2}]
        set OwnListHold 0
        if {$told} { $omemo EmitTrustList $accountJid 1 }
        foreach dev $left { $self QueueBundle [list $accountJid $dev $p] 0 }
        $self PumpBundleFetches
    }

    # {*}$cmd once the keys of those of our own $devices that have none here
    # are in, or could not be had: at once when there is nothing to ask for.
    # For what one of them signed (the sync store's items), at a sign-in the
    # keys of all the others wait behind (WarmBundles).
    method OwnKeys {devices cmd} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set ask {}
        if {[$omemo IdentityLoaded] && $accountJid ne ""} {
            foreach dev [lsort -unique $devices] {
                if {$dev eq "" || $dev == $Device || [dict getdef [$omemo Row $accountJid $dev] key ""] ne ""} continue
                foreach p $::xmpp::client::omemo::PROFILES {
                    if {$dev ni [$omemo ListOf $accountJid $p]
                            || [dict getdef $Bundles [list $accountJid $dev $p] failed 0]
                            || [$self RefusedRecently $accountJid $dev $p]} continue
                    lappend ask $dev $p
                    break
                }
            }
        }
        if {![llength $ask]} {
            {*}$cmd
            return
        }
        set serial [incr KeyAskSerial]
        dict set KeyAsks $serial [dict create left [expr {[llength $ask] / 2}] cmd $cmd]
        foreach {dev p} $ask {
            $self FetchBundle $accountJid $dev $p [mymethod OwnKeyIn $serial] 1
        }
    }

    method OwnKeyIn {serial jid dev p ok} {
        if {![dict exists $KeyAsks $serial]} return
        dict with KeyAsks $serial { incr left -1 }
        if {$left > 0} return
        dict unset KeyAsks $serial
        {*}$cmd
    }

    # $key into the bundle queue: at its front when $urgent, else at its end.
    method QueueBundle {key urgent} {
        if {$urgent} {
            dict unset BundleQueue $key
            set seq [incr BundleSeq]
            dict set BundleUrgentAt $key $seq
            lappend BundleUrgent [list $key $seq]
            # The stale entries go once they outnumber the live ones, so
            # asks again cannot grow the stack.
            if {[llength $BundleUrgent] > 2 * [dict size $BundleUrgentAt]} {
                set BundleUrgent [lmap e $BundleUrgent {
                    if {[dict getdef $BundleUrgentAt [lindex $e 0] ""] ne [lindex $e 1]} continue
                    set e
                }]
            }
        } else {
            dict set BundleQueue $key 1
        }
    }

    # $key out of the bundle queue, wherever it is (a stale stack entry stays
    # behind for the pop to skip).
    method UnqueueBundle {key} {
        dict unset BundleQueue $key
        dict unset BundleUrgentAt $key
    }

    # The front of the bundle queue, taken off it; "" when it is empty.
    method PopBundle {} {
        while {[llength $BundleUrgent]} {
            lassign [lpop BundleUrgent] key seq
            if {[dict getdef $BundleUrgentAt $key ""] eq $seq} {
                dict unset BundleUrgentAt $key
                return $key
            }
        }
        # The first key, read without holding the dict (an unset under its
        # `dict for` would copy it).
        set key ""
        dict for {k -} $BundleQueue { set key $k; break }
        if {$key ne ""} { dict unset BundleQueue $key }
        return $key
    }

    # Send queued fetches while there is room; one is on the wire while its
    # deadline runs.
    method PumpBundleFetches {} {
        while {[dict size $BundleTimers] - [dict size $NowFetches] < $::xmpp::client::omemo::MAX_BUNDLE_FETCHES} {
            set key [$self PopBundle]
            if {$key eq ""} break
            $self SendBundleFetch {*}$key
        }
    }

    # Whether a key of $jid's may be asked for past the queue.
    method RoomNow {jid} {
        expr {[dict size $NowFetches] < $::xmpp::client::omemo::MAX_NOW_FETCHES
            && [lsearch -exact -index 0 [dict keys $NowFetches] $jid] < 0}
    }

    method SendNow {key} {
        dict set NowFetches $key 1
        $self SendBundleFetch {*}$key
    }

    method SendBundleFetch {jid dev p} {
        set key [list $jid $dev $p]
        dict set BundleTimers $key [tacky::clock after $::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS \
            [mymethod OnBundleFetchTimeout $jid $dev $p]]
        $omemo PepGet $jid [bundleQuery $p $dev] [mymethod OnFetchedBundle [$omemo Generation] $jid $dev $p]
    }

    # A key's waiters, taken with its deadline, and the next queued fetch sent
    # in its place; empty when the deadline answered them already.
    method TakeBundleWaiters {key} {
        if {[dict exists $BundleTimers $key]} {
            tacky::clock after cancel [dict get $BundleTimers $key]
            dict unset BundleTimers $key
        }
        dict unset NowFetches $key
        $self UnqueueBundle $key
        $self PumpBundleFetches
        if {![dict exists $BundleWaiters $key]} { return [list] }
        set waiters [dict get $BundleWaiters $key]
        dict unset BundleWaiters $key
        set jid [lindex $key 0]
        dict incr BundlesOf $jid -1
        if {[dict get $BundlesOf $jid] <= 0} { dict unset BundlesOf $jid }
        return $waiters
    }

    # A device left pending holds every send to the chat: give up well inside
    # the IQ layer's own timeout.
    method OnBundleFetchTimeout {jid dev p} {
        set accountJid [$omemo AccountJid]
        set waiters [$self TakeBundleWaiters [list $jid $dev $p]]
        if {[$self KeepStaleBundle $jid $dev $p]} {
            jlog debug "OMEMO bundle fetch $jid/$dev ($p): timed out, the bundle fetched before kept"
            notify $waiters $jid $dev $p 1
            $self ResolvedBundleFetch $jid
            return
        }
        jlog debug "OMEMO bundle fetch $jid/$dev ($p): timed out, giving up"
        dict set Bundles [list $jid $dev $p] failed 1
        $omemo Changed
        if {$jid ne $accountJid} { $self PeerBundleUnavailable $jid $dev $p 0 }
        notify $waiters $jid $dev $p 0
        $self ResolvedBundleFetch $jid
    }

    method OnFetchedBundle {gen jid dev p stanza} {
        set accountJid [$omemo AccountJid]
        # Before the waiters are taken: a stale reply must not answer the
        # new connection's fetch of the same key, which keeps its timer and
        # its waiters for its own reply.
        if {[$omemo Stale $gen "bundle fetch $jid/$dev ($p)"]} return
        set waiters [$self TakeBundleWaiters [list $jid $dev $p]]
        if {![$omemo IdentityLoaded]} return
        # ok: taken; refused: a bundle, not taken; gone: the server says
        # there is none; failed: no answer to go by (a timeout, forbidden).
        if {[xsearch $stanza -get @type] eq "error"} {
            jlog debug "OMEMO bundle fetch $jid/$dev ($p): error\
                ([xsearch $stanza error * -gather tag])"
            set outcome [expr {[llength [xsearch $stanza error item-not-found]] ? "gone" : "failed"}]
        } else {
            set bnode [$self FindBundle $stanza $p $dev]
            if {$bnode eq ""} {
                jlog debug "OMEMO bundle fetch $jid/$dev ($p): no bundle in reply"
                set outcome gone
            } else {
                set outcome [expr {[$self TakeBundle $jid $dev $p $bnode] ? "ok" : "refused"}]
            }
        }
        # No answer to go by, where a bundle fetched before is at hand (a
        # stale one fetched again: BundleStale): that one is kept, as it
        # was before it went stale. A bundle refused or gone is not.
        if {$outcome eq "failed" && [$self KeepStaleBundle $jid $dev $p]} { set outcome ok }
        set ok [expr {$outcome eq "ok"}]
        if {!$ok} { dict set Bundles [list $jid $dev $p] failed 1 }
        $omemo Changed
        if {$jid ne $accountJid} {
            switch -- $outcome {
                ok      { $self PeerBundleHad $jid $dev $p }
                refused {
                    # Fetching it again changes nothing.
                    dict unset SendRefetch [list $jid $dev $p]
                }
                default { $self PeerBundleUnavailable $jid $dev $p [expr {$outcome eq "gone"}] }
            }
        } elseif {$outcome eq "gone"} {
            $omemo OwnBundleGone $dev $p
        } else {
            # Anything but the server's word that it is not there starts over.
            if {$ok} { $omemo RetryDone OwnNew [list $dev $p] }
            $omemo OwnGoneDone [list $dev $p]
        }
        notify $waiters $jid $dev $p $ok
        $self ResolvedBundleFetch $jid
    }

    # Whether the bundle in $slot ({jid device profile}) was fetched longer
    # ago than BUNDLE_MAX_AGE_MS, so a session is not started from it before
    # it is fetched again (Plan, Rekey).
    method BundleStale {slot} {
        expr {[tacky::clock milliseconds] - [dict getdef $Bundles $slot at 0]
            > $::xmpp::client::omemo::BUNDLE_MAX_AGE_MS}
    }

    # A stale bundle's fetch again that had no answer to go by: the bundle
    # fetched before is kept, fresh for another BUNDLE_MAX_AGE_MS, so the
    # device is written to from it as it was before it went stale rather
    # than left out of the send (1); 0 when there is none to keep.
    method KeepStaleBundle {jid dev p} {
        set slot [list $jid $dev $p]
        if {[dict getdef $Bundles $slot bundle ""] eq ""
                || [dict getdef $Bundles $slot failed 0]} { return 0 }
        dict set Bundles $slot at [tacky::clock milliseconds]
        return 1
    }

    # A fetched <bundle/> read and taken (SetBundle): 1, or 0 when it was
    # refused, which is warned about once per device and reason a run.
    method TakeBundle {jid dev p bnode} {
        set accountJid [$omemo AccountJid]
        set k [list $jid $dev $p]
        set before [$omemo Fingerprint $jid $dev]
        set rowBefore [$omemo Row $jid $dev]
        # A device kept as unlisted (strays.tcl) gets no row by its bundle,
        # which a Megolm device's binding asks for (VoiceVouch): with one it
        # would be a device like any other.
        if {$rowBefore eq "" && [$omemo UnlistedOf $jid $dev] ne "" && ![llength [$omemo ListedProfiles $jid $dev]]} {
            jlog debug "OMEMO bundle fetch $jid/$dev ($p): on no device list, not taken"
            return 0
        }
        if {[catch {
            set parsed [bundleFromNode $bnode $p skipped]
            if {[llength $skipped]} {
                # A client numbering its pre-keys from 0 publishes id 0 at
                # every fetch.
                $self WarnOnce SkippedPrekeys $k $skipped "OMEMO bundle fetch $jid/$dev ($p):\
                    ignoring [llength $skipped] pre-key(s) with an unusable id\
                    ([join $skipped {, }]); [llength [dict get $parsed prekeys]] left"
            }
            $self SetBundle $jid $dev $parsed
            # No list names it: no device like any other until one does
            # (strays.tcl).
            if {$rowBefore eq "" && ![llength [$omemo ListedProfiles $jid $dev]]} {
                $omemo PutRow $jid $dev [dict replace [$omemo Row $jid $dev] early $p]
            }
        } err opts]} {
            set ec [dict get $opts -errorcode]
            if {$ec eq {TACKY_OMEMO UNTRUSTED}} {
                jlog warn "OMEMO $jid/$dev: its bundle carries another identity key\
                    than the one pinned; refused"
                if {[$omemo Row $jid $dev] ne $rowBefore} { $omemo OnIdentityChanged $jid $dev }
            } elseif {[lrange $ec 0 1] eq {TACKY_OMEMO EMPTY_BUNDLE}} {
                # A bundle its device never filled in: nothing to fix here.
                jlog inform "OMEMO bundle fetch $jid/$dev ($p): $err;\
                    skipping the device"
                $self KeepRefusal $jid $dev $p $err
            } else {
                $self WarnOnce RefusedBundles $k $err "OMEMO bundle fetch $jid/$dev ($p): $err"
                # Public key material, and what a refusal is diagnosed by.
                jlog debug "OMEMO bundle fetch $jid/$dev ($p): refused $bnode"
                $self KeepRefusal $jid $dev $p $err
            }
            return 0
        }
        dict unset RefusedBundles $k
        $self DropRefusal $jid $dev $p
        # A device seen for the first time got a trust row.
        if {[$omemo Fingerprint $jid $dev] ne $before} {
            if {$OwnListHold && $jid eq $accountJid} {
                set OwnListHold 2
            } elseif {$jid eq $accountJid} {
                $omemo EmitTrustList $jid 1
            } else {
                $omemo TellLater $jid
            }
        }
        jlog debug "OMEMO bundle fetch $jid/$dev ($p): ok"
        return 1
    }

    # $message at warning level when $value is new for $key in the dict
    # $var, which then keeps it; at debug level, marked again, when not.
    method WarnOnce {var key value message} {
        upvar 0 $var seen
        if {[dict getdef $seen $key ""] ne $value} {
            jlog warn $message
            dict set seen $key $value
        } else {
            jlog debug "$message (again)"
        }
    }

    # A peer's device whose bundle could not be had is left out of sends
    # (Plan) until one is taken. One the server said is not there is asked for
    # again a few times, and any of them once more by a send that reaches no
    # one (RefetchForSend), since a device may only not have published yet.
    method PeerBundleUnavailable {jid dev p gone} {
        set key [list $jid $dev $p]
        dict set BundleUnavailable $key [dict exists $SendRefetch $key]
        dict unset SendRefetch $key
        if {!$gone} return
        $omemo Retry PeerGone $key $::xmpp::client::omemo::PEER_BUNDLE_RECHECK_MS \
            $::xmpp::client::omemo::PEER_BUNDLE_RECHECKS "" [mymethod RecheckPeerBundle $jid $dev $p]
    }

    method PeerBundleHad {jid dev p} {
        set key [list $jid $dev $p]
        dict unset BundleUnavailable $key
        dict unset SendRefetch $key
        dict unset CallRefetched $key
        $omemo RetryDone PeerGone $key
    }

    method RecheckPeerBundle {jid dev p} {
        if {![$omemo RetryFired PeerGone [list $jid $dev $p]]} return
        # Off the list since: nobody wants it.
        if {$dev ni [$omemo ListOf $jid $p]} return
        $self FetchBundle $jid $dev $p
    }

    # A send to $chatJid under $ps reached no one: its listed devices whose
    # bundle could not be had are fetched again (once per failure that was not
    # a send's own fetch), and one being fetched is waited for. Whether the
    # send should wait (TACKY_OMEMO_NOT_READY) rather than fail.
    method RefetchForSend {chatJid ps} {
        set wait 0
        foreach p $ps {
            foreach dev [$omemo ListOf $chatJid $p] {
                set key [list $chatJid $dev $p]
                if {[dict exists $BundleWaiters $key]} {
                    set wait 1
                } elseif {[dict exists $BundleUnavailable $key]
                        && ![dict get $BundleUnavailable $key]} {
                    jlog debug "OMEMO $chatJid/$dev ($p): no bundle yet; a send asks again"
                    dict set SendRefetch $key 1
                    $self FetchBundle $chatJid $dev $p {} 1
                    set wait 1
                }
            }
        }
        return $wait
    }

    # The same for a call's seal, to device $dev of $jid alone: its fetch goes
    # past the queue, once a call (prepareDevice), and is the call's own. The
    # one a send has is left to it, or a message after a failed call would
    # fail where it waits for the key otherwise.
    method RefetchForCall {jid dev ps} {
        set wait 0
        foreach p $ps {
            if {$dev ni [$omemo ListOf $jid $p]} continue
            set key [list $jid $dev $p]
            if {[dict exists $BundleWaiters $key]} {
                # Out already, or in the queue and sent with a place free.
                $self FetchBundle $jid $dev $p {} now
                set wait 1
            } elseif {[dict exists $BundleUnavailable $key] && ![dict exists $CallRefetched $key]} {
                jlog debug "OMEMO $jid/$dev ($p): no bundle yet; a call asks again"
                dict set CallRefetched $key 1
                $self FetchBundle $jid $dev $p {} now
                set wait 1
            }
        }
        return $wait
    }

    # The <bundle/> for $dev in a pubsub reply or event; where one node holds
    # every device's (not perDevice), the item's id must be $dev's.
    method FindBundle {stanza p dev} {
        set perDevice [prof $p perDevice]
        foreach path {{pubsub items item} {event items item}} {
            foreach item [xsearch $stanza {*}$path] {
                if {!$perDevice} {
                    set id [xsearch $item -get @id]
                    if {$id ne "" && $id != $dev} continue
                }
                set found [xsearch $item bundle -ns [ns $p]]
                if {[llength $found]} { return [lindex $found 0] }
            }
        }
        return ""
    }

    # Once nothing is in flight for a peer, wake the sends parked on it; on a
    # failure too, or the last device's failure would leave them parked until
    # the next connection.
    method ResolvedBundleFetch {jid} {
        set accountJid [$omemo AccountJid]
        if {[dict exists $BundlesOf $jid]} return
        # What was held for these is told now (TellHeld).
        $omemo TellNowWhatWaits
        if {$jid eq $accountJid} {
            $client bus publish omemo:<SelfReady>
        } else {
            $client bus publish omemo:<SessionReady> -jid $jid
            $omemo WakeRoomsOf $jid
        }
    }

    # A device's fetched bundle, checked, its key pinned at first sight, and
    # kept for sessions to start from (Bundles). Raises, recording nothing but
    # a changed key:
    #   {TACKY_OMEMO ENCODING}   a :2 bundle in OMEMO 0.3's form (below)
    #   {TACKY_OMEMO CRYPTO}     the signed pre-key's signature does not
    #                            verify, so a forged first bundle cannot
    #                            choose the pin
    #   {TACKY_OMEMO UNTRUSTED}  another key than the pin, recorded as the
    #                            device's new key (KeyChanged), or a device
    #                            already compromised
    method SetBundle {jid dev bundle} {
        set p [dict get $bundle profile]
        set ik [dict get $bundle identity_key]
        # OMEMO 2 publishes a 32-byte Ed25519 identity, as every :2 client
        # does. A :2 bundle with the 33-byte X25519 key, its signed pre-key
        # the same and libsignal's signature over it, is a 0.3 bundle under
        # the :2 name, which older builds of this library published. Its
        # signature is the identity's own, but taken as speaking :2 the device
        # would get sessions it cannot read and, once proven, lose 0.3
        # (Downgraded): refused, and named for what it is rather than as a bad
        # signature.
        if {$p eq "v2" && [string length $ik] == 33 && [string index $ik 0] eq "\x05"} {
            return -code error -errorcode {TACKY_OMEMO ENCODING} \
                "its OMEMO 2 bundle carries an OMEMO 0.3 identity key (33 bytes\
                beginning 0x05, where OMEMO 2 publishes a 32-byte Ed25519 key)"
        }
        set ik [raw $ik]
        # 0.3 signs the key with its 0x05 byte (XEdDSA); :2 the 32 bytes
        # (Ed25519 under the identity's Ed25519 form).
        set spk [prof $p keyPrefix][raw [dict get $bundle signed_pre_key]]
        if {[catch {tacky::omemo::ratchet verify $ik $spk [dict get $bundle signature] \
                {*}[popt $p]} ok] || !$ok
                || [catch {pinOf $p $ik} key]} {
            return -code error -errorcode {TACKY_OMEMO CRYPTO} \
                "the signed pre-key's signature does not verify under the identity key"
        }
        set row [$omemo Row $jid $dev]
        if {$row ne "" && [dict get $row key] ne $key} {
            if {![$omemo AutoAcceptKey $jid $dev $key]} {
                $omemo KeyChanged $jid $dev $key
                return -code error -errorcode {TACKY_OMEMO UNTRUSTED} "the identity key changed"
            }
            set row [$omemo Row $jid $dev]
        }
        if {[dict getdef $row trust ""] eq "compromised"} {
            return -code error -errorcode {TACKY_OMEMO UNTRUSTED} "the device is compromised"
        }
        set pending ""
        if {$row eq ""} {
            set pending [$omemo NewRowTrust $jid $dev]
            set row [dict create key $key trust [expr {$pending eq "" ? "undecided" : $pending}] \
                new_key "" proven {} first_seen 0 last_active 0]
        }
        set made [expr {[$omemo Row $jid $dev] eq ""}]
        if {$p ni [dict get $row proven]} { dict lappend row proven $p }
        # The key as OMEMO 2 published it, which labels are checked under: a
        # peer's Ed25519 key may have its sign bit set, which the pin's
        # conversion loses.
        if {$p eq "v2"} { dict set row key_v2 [binary encode hex $ik] }
        if {$row ne [$omemo Row $jid $dev]} { $omemo PutRow $jid $dev $row }
        if {$made} { $omemo NewRowMade $jid $dev }
        $omemo Changed
        dict set Bundles [list $jid $dev $p] [dict create bundle $bundle failed 0 used 0 \
            at [tacky::clock milliseconds]]
        if {$pending ne ""} {
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state $pending
            $omemo EmitTrustList $jid
        }
    }
    # Of the bundle fetched for a device under $p: itself, "" while none;
    # whether it could not be had, or no session came of it; whether a
    # session was made of it; the last two with $on 1 to say so.
    method BundleOf {jid dev p} { dict getdef $Bundles [list $jid $dev $p] bundle "" }
    method BundleFailed {jid dev p {on 0}} {
        if {$on} { dict set Bundles [list $jid $dev $p] failed 1 }
        dict getdef $Bundles [list $jid $dev $p] failed 0
    }
    method BundleUsed {jid dev p {on 0}} {
        if {$on} { dict set Bundles [list $jid $dev $p] used 1 }
        dict getdef $Bundles [list $jid $dev $p] used 0
    }
    method DropBundle {jid dev p} { dict unset Bundles [list $jid $dev $p] }

    # Whether a bundle of $jid's is on its way.
    method BundlesComing {jid} { dict exists $BundlesOf $jid }

    # The account's archive walk began: what a list would fetch waits for
    # its end, or for WARM_HOLD_MS; and whether anything waits so.
    method hold {} {
        set WarmDue 0
        tacky::clock after cancel $WarmToken
        set WarmToken [tacky::clock after $::xmpp::client::omemo::WARM_HOLD_MS [mymethod ReleaseWarm]]
    }
    method waits {} { expr {[dict size $WarmHeld] || [dict size $WarmKeys]} }

    # The connection is gone, and with it every bundle and who waits for
    # one. The refusals kept live on.
    method down {} {
        foreach v {Bundles BundleWaiters BundleUnavailable SendRefetch CallRefetched BundlesOf WarmHeld WarmKeys KeyAsks
                BundleQueue BundleUrgent BundleUrgentAt} {
            set $v {}
        }
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_bundles { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
