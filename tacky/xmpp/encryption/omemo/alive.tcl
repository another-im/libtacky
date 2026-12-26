if 0 {
    tacky_omemo_alive - which devices are still written to: the OMEMO
    module's part `alive`.

    A device of ours is taken off our list when its bundle is gone from the
    server twice over (OwnBundleGone), or when it was not heard for thirty
    days of which this device watched (PruneIdleOwn); it is left out of a
    send while our key exchange to it stands unanswered for a week
    (OwnKexSilent). Any device is left out once it was keyed 300 of our
    messages in 30 days and never heard (UnheardOf), a peer's only while
    another usable one of its is left, so that no send fails for it.

    Kept in the store: the counts of messages keyed (module omemo, unheard),
    what of ours is open, pruned and checked (module omemo_own).

    The check it keeps: a peer's key exchanges spend at most so many of our
    pre-keys in a while, a stranger's fewer (KexBudget).

    Across a connection live the counts, the budget and how long we were
    away; `down` and CancelOwnGone drop the rest, `keep` stores what waits.
}

tacky::type tacky_omemo_alive {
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

    # bare JID -> the clock-ms of each pre-key its live key exchanges spent
    # in KEX_BUDGET_MS, and JID -> the end of the window it was told past
    # it in (logged once a window). Kept across reconnects.
    variable KexSpent {}
    variable KexTold {}

    # Our other devices whose bundle was found gone (OwnBundleGone): {device
    # profile} -> the recheck's timer, "" once sent.
    variable OwnGone {}
    # profile -> when CheckOwnBundles asked this connection, and the devices
    # whose bundle it is fetching because the answer did not name it.
    variable OwnChecked {}
    variable OwnCheckLeft {}

    # device -> the lists PruneIdleOwn took it off this connection.
    variable OwnIdle {}
    # {device profile} -> when our key exchange to that device of ours was
    # first seen unanswered (Wrap; OwnKexSilent), stored as OWN_MODULE
    # kex_open; "-" until read.
    variable OwnKexOpen -

    # "jid device" -> {n N since S}: the messages keyed for that device since
    # it was last heard from, and when the first of them was (NoteWritten,
    # UnheardStale), stored as MODULE unheard, and whether it was read. The
    # timer of its store and when it was last stored (clock-ms), and the
    # devices told left out this connection.
    variable Unheard {}
    variable UnheardLoaded 0
    variable UnheardToken ""
    variable UnheardStored 0
    variable UnheardTold {}
    # How long this device was away before this connection (NoteWatching), -1
    # when unknown.
    variable AwayFor -1

    # The dict kept in one row of $module, less the entries $test (a script
    # over $vars, key and value) says no to; {} for none, or one that does
    # not read. The test runs here: its names are none of this method's own.
    method KeptDict {module key vars test} {
        if {[catch {$omemo Text $module $key} v] || [catch {dict size $v}]} { return {} }
        dict filter $v script $vars $test
    }

    # Whether our other $devices, their keys known, still have a bundle under
    # $p, asked with one disco#items instead of a bundle each: our account's
    # nodes name every 0.3 bundle, the :2 bundles node's items every :2 one
    # (XEP-0060 §5.5). Once OWN_BUNDLES_CHECK_S, the time kept as OWN_MODULE
    # bundles_checked {profile -> SECS}. The answer never says a device's
    # bundle is gone: what it does not name has its bundle fetched, and that
    # fetch says (OnFetchedBundle, OwnBundleGone), so a server that lists no
    # nodes or items, or cuts the list, costs what it did before, once a day.
    # The time is kept only once every bundle was seen, so one found gone is
    # looked at again at the next start until it is off the list.
    method CheckOwnBundles {p devices} {
        set accountJid [$omemo AccountJid]
        set now [tacky::clock seconds]
        foreach at [list [dict getdef $OwnChecked $p 0] [dict getdef [$self OwnCheckedAt] $p 0]] {
            if {$at <= $now && $now - $at < $::xmpp::client::omemo::OWN_BUNDLES_CHECK_S} return
        }
        dict set OwnChecked $p $now
        set node [expr {[prof $p perDevice] ? {} : [list -node [bundlesNode $p]]}]
        $client iq request -type get -to $accountJid \
            -payload [j query -ns $::xmpp::client::omemo::NS_DISCO_ITEMS {*}$node] \
            -command [mymethod OnOwnBundlesNamed [$omemo Generation] $p $devices]
    }

    method OwnCheckedAt {} {
        $self KeptDict $::xmpp::client::omemo::OWN_MODULE bundles_checked {p at} { string is wide -strict $at }
    }

    method OnOwnBundlesNamed {gen p devices stanza} {
        set accountJid [$omemo AccountJid]
        if {[$omemo Stale $gen "our $p bundles' names"]} return
        if {![$omemo IdentityLoaded]} return
        set cond [errorCondition $stanza]
        if {$cond ne "" && ![listErrorIsFinal $stanza]} {
            # No answer to go by: asked again at the next connect.
            jlog debug "OMEMO our $p bundles were not checked: $cond"
            return
        }
        set named {}
        if {$cond eq ""} {
            set prefix [prof $p bundles]
            foreach item [xsearch $stanza query item] {
                if {[prof $p perDevice]} {
                    set node [xsearch $item -get @node]
                    if {![string match $prefix* $node]} continue
                    dict set named [string range $node [string length $prefix] end] 1
                } else {
                    dict set named [xsearch $item -get @name] 1
                }
            }
        }
        set left [lmap d $devices {
            if {[dict exists $named $d] || $d ni [$omemo ListOf $accountJid $p]} continue
            set d
        }]
        if {![llength $left]} {
            $self OwnBundlesSeen $p
            return
        }
        dict set OwnCheckLeft $p $left
        foreach dev $left { $omemo FetchBundle $accountJid $dev $p [mymethod OwnBundleSeen] }
    }

    # A bundle CheckOwnBundles had to fetch: $ok when it is there.
    method OwnBundleSeen {jid dev p ok} {
        if {!$ok || ![dict exists $OwnCheckLeft $p]} return
        set left [lsearch -all -inline -not -exact [dict get $OwnCheckLeft $p] $dev]
        dict set OwnCheckLeft $p $left
        if {[llength $left]} return
        dict unset OwnCheckLeft $p
        $self OwnBundlesSeen $p
    }

    method OwnBundlesSeen {p} {
        set at [$self OwnCheckedAt]
        dict set at $p [tacky::clock seconds]
        catch {$omemo PutText $::xmpp::client::omemo::OWN_MODULE bundles_checked $at}
    }

    # Another device of ours has no bundle under $p (item-not-found, or the :2
    # node without its item): no one can encrypt to it, yet every peer fetches
    # its bundle at every first message. It is taken off our $p list, on the
    # server's word alone (never a failed fetch or a bundle that did not
    # verify), only when a second fetch STALE_OWN_RECHECK_MS later says the
    # same (it may only just have listed itself), and only from that profile.
    # A device still in use puts itself back at its next connect. A
    # reinstalled app's old device, whose bundle stays, is PruneIdleOwn's.
    method OwnBundleGone {dev p} {
        set Device [$omemo DeviceId]
        if {$dev == $Device} return
        set key [list $dev $p]
        # Asked again sooner first: until its bundle is in, it has no key for
        # anyone to trust.
        $omemo Retry OwnNew $key $::xmpp::client::omemo::NEW_OWN_RECHECK_MS \
            $::xmpp::client::omemo::NEW_OWN_RECHECKS "" [mymethod RecheckNewOwn $dev $p]
        if {![dict exists $OwnGone $key]} {
            dict set OwnGone $key [tacky::clock after $::xmpp::client::omemo::STALE_OWN_RECHECK_MS \
                [mymethod RecheckOwnBundle $dev $p]]
            return
        }
        # The recheck has not gone out yet.
        if {[dict get $OwnGone $key] ne ""} return
        dict unset OwnGone $key
        $omemo PruneOwnDevice $dev $p
    }

    method RecheckNewOwn {dev p} {
        set accountJid [$omemo AccountJid]
        if {![$omemo RetryFired OwnNew [list $dev $p]]} return
        if {$dev ni [$omemo ListOf $accountJid $p]} return
        $omemo FetchBundle $accountJid $dev $p
    }

    method RecheckOwnBundle {dev p} {
        set accountJid [$omemo AccountJid]
        set key [list $dev $p]
        if {![dict exists $OwnGone $key]} return
        dict set OwnGone $key ""
        $omemo FetchBundle $accountJid $dev $p
    }

    # Our other device $dev was just written a key under $p, as a key
    # exchange ($kex 1) or in a session it has answered ($kex 0): when an
    # exchange was first seen open is kept (OwnKexOpen) until one is answered.
    method NoteOwnKex {dev p kex} {
        set accountJid [$omemo AccountJid]
        set open [$self OwnKexOpenRead]
        set key [list $dev $p]
        if {$kex == [dict exists $open $key]} return
        if {$kex} {
            dict set open $key [tacky::clock seconds]
        } else {
            dict unset open $key
        }
        # Only devices still on our lists are kept, or the row would grow
        # with every reinstall.
        set OwnKexOpen [dict filter $open script {k at} {
            expr {[lindex $k 0] in [$omemo ListOf $accountJid [lindex $k 1]]}
        }]
        catch {$omemo PutText $::xmpp::client::omemo::OWN_MODULE kex_open $OwnKexOpen}
    }

    method OwnKexOpenRead {} {
        if {$OwnKexOpen ne "-"} { return $OwnKexOpen }
        set OwnKexOpen [$self KeptDict $::xmpp::client::omemo::OWN_MODULE kex_open {k at} {
            expr {[llength $k] == 2 && [string is wide -strict $at]}
        }]
        return $OwnKexOpen
    }

    # Whether our device $dev is left out of a send under $p: our key
    # exchange to it has been open OWN_KEX_SILENT_DAYS, and nothing of it has
    # read here since it opened (its row's last_active). It is back in once
    # it is heard from: a message of its own, or its answer to the exchange.
    method OwnKexSilent {dev p} {
        set accountJid [$omemo AccountJid]
        set open [$self OwnKexOpenRead]
        set key [list $dev $p]
        if {![dict exists $open $key]} { return 0 }
        set since [dict get $open $key]
        if {[tacky::clock seconds] - $since < $::xmpp::client::omemo::OWN_KEX_SILENT_DAYS * 86400} {
            return 0
        }
        set row [$omemo Row $accountJid $dev]
        if {$row ne "" && [dict get $row last_active] >= $since} { return 0 }
        jlog debug "OMEMO our device $dev ($p): its key exchange open since\
            [clock format $since -format %Y-%m-%d -gmt 1], nothing heard; no key for it"
        return 1
    }

    method UnheardRead {} {
        $self UnheardLoad
        return $Unheard
    }

    # Unheard read from the store once; answers nothing, so a caller that
    # changes it holds no second reference (which would make it a copy).
    method UnheardLoad {} {
        if {$UnheardLoaded} return
        set UnheardLoaded 1
        set Unheard [$self KeptDict $::xmpp::client::omemo::MODULE unheard {k e} {
            expr {[llength $k] == 2 && ![catch {dict size $e}]
                && [string is wide -strict [dict getdef $e n ""]]
                && [string is wide -strict [dict getdef $e since ""]]}
        }]
        return
    }

    # $heard 1: a count went, which is stored at idle: brought back by a
    # crash it would leave a device out that was heard.
    method StoreUnheardSoon {{heard 0}} {
        if {$heard} {
            tacky::clock after cancel $UnheardToken
            set UnheardToken [tacky::clock after idle [mymethod StoreUnheard]]
            return
        }
        if {$UnheardToken ne ""} return
        set every $::xmpp::client::omemo::UNHEARD_STORE_MS
        set wait [expr {$UnheardStored + $every - [tacky::clock milliseconds]}]
        set UnheardToken [tacky::clock after [expr {max(0, min($wait, $every))}] [mymethod StoreUnheard]]
    }

    method StoreUnheard {} {
        set UnheardToken ""
        if {!$UnheardLoaded} return
        set UnheardStored [tacky::clock milliseconds]
        catch {$omemo PutText $::xmpp::client::omemo::MODULE unheard $Unheard}
    }

    # A key for $jid's device $dev went into a message of ours.
    # Changed in place: a copy held while it changes (UnheardRead's answer
    # in a local) made each a copy of every device's entry, per device
    # keyed, per send.
    method NoteWritten {jid dev} {
        $self UnheardLoad
        set k [list $jid $dev]
        if {[dict exists $Unheard $k]} {
            dict set Unheard $k n [expr {[dict get $Unheard $k n] + 1}]
        } else {
            dict set Unheard $k [dict create n 1 since [tacky::clock seconds]]
        }
        $self StoreUnheardSoon
    }

    # $jid's device $dev was heard from (a message of its own read here, an
    # answer, a heartbeat), or forgotten: its count starts over.
    method NoteHeard {jid dev} {
        $self UnheardLoad
        set k [list $jid $dev]
        if {![dict exists $Unheard $k]} return
        dict unset Unheard $k
        dict unset UnheardTold $k
        $self StoreUnheardSoon 1
    }

    # Whether $jid's device $dev has been keyed UNHEARD_MESSAGES of our
    # messages over UNHEARD_DAYS with no word from it.
    method UnheardStale {jid dev} {
        set u [$self UnheardRead]
        set k [list $jid $dev]
        if {![dict exists $u $k]} { return 0 }
        set e [dict get $u $k]
        expr {[dict get $e n] >= $::xmpp::client::omemo::UNHEARD_MESSAGES
            && [tacky::clock seconds] - [dict get $e since] >= $::xmpp::client::omemo::UNHEARD_DAYS * 86400}
    }

    # The devices of $jid among $devs that a send leaves out as unheard
    # (UnheardStale). A peer keeps them all when no other usable device of
    # its is left, so the rule never makes a send fail; our own account has
    # this device besides. Each is told once a connection.
    method UnheardOf {jid devs verified {room ""} {blind ""} {guest ""}} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set out {}
        foreach dev $devs {
            if {$jid eq $accountJid && $dev == $Device} continue
            if {[$self UnheardStale $jid $dev]} { lappend out $dev }
        }
        if {![llength $out]} { return {} }
        if {$jid ne $accountJid} {
            set kept 0
            foreach dev $devs {
                if {$dev ni $out && [$omemo Usable $jid $dev $verified $blind $room $guest]} { set kept 1; break }
            }
            if {!$kept} { return {} }
        }
        foreach dev $out {
            set k [list $jid $dev]
            if {[dict exists $UnheardTold $k]} continue
            dict set UnheardTold $k 1
            set e [dict get [$self UnheardRead] $k]
            jlog inform "OMEMO $jid/$dev left out of our sends: [dict get $e n] of our\
                messages since [clock format [dict get $e since] -format %Y-%m-%d -gmt 1]\
                and nothing heard from it; back once it is"
        }
        return $out
    }

    # The last one KexBudget counted for $jid was undone, and is not his doing.
    method KexUncounted {jid} {
        if {[dict exists $KexSpent $jid]} { dict set KexSpent $jid [lrange [dict get $KexSpent $jid] 0 end-1] }
    }

    # Whether a live key exchange from $jid may spend one of our one-time
    # pre-keys: fewer than KEX_BUDGET (a contact, a room member) or
    # KEX_BUDGET_STRANGER (anyone else) spent for $jid in KEX_BUDGET_MS;
    # counted when it may. Our own account's devices are not counted.
    method KexBudget {jid} {
        set accountJid [$omemo AccountJid]
        if {$jid eq $accountJid} { return 1 }
        set now [tacky::clock milliseconds]
        set window $::xmpp::client::omemo::KEX_BUDGET_MS
        set times [lmap t [dict getdef $KexSpent $jid {}] {
            if {$t > $now || $now - $t >= $window} continue
            set t
        }]
        set max [expr {[$omemo DecisionPeer $jid]
            ? $::xmpp::client::omemo::KEX_BUDGET : $::xmpp::client::omemo::KEX_BUDGET_STRANGER}]
        if {[llength $times] >= $max} {
            dict set KexSpent $jid $times
            if {[dict getdef $KexTold $jid 0] <= $now} {
                dict set KexTold $jid [expr {[lindex $times 0] + $window}]
                jlog warn "OMEMO $jid: its key exchanges spent [llength $times] of our pre-keys in\
                    [expr {$window / 60000}] min; more are not taken for now"
            }
            return 0
        }
        if {[dict size $KexSpent] >= 512} {
            set KexSpent [dict filter $KexSpent script {j ts} {
                expr {[llength $ts] && $now - [lindex $ts end] < $window}
            }]
            set KexTold [dict filter $KexTold script {j until} { expr {$until > $now} }]
        }
        lappend times $now
        dict set KexSpent $jid $times
        return 1
    }

    # Our other devices on our $p list that went OWN_IDLE_DAYS without a sign
    # of life leave it: a reinstall leaves its old device listed with its
    # bundle, nothing else removes it, and every peer encrypts to it. A sign
    # of life is the latest of
    #   - last_active: its latest message that decrypted here, dated by the
    #     stamp we can vouch for;
    #   - first_seen: when it was first heard from, or first asked after
    #     (NoteSeen), so a fresh install watches a whole window before it
    #     judges, and an archived old message does not make a device look idle;
    #   - the last time this pruned it (IdlePrunedAt): one that put itself back
    #     is in use, and is left alone for another window.
    # Never this device, nor one without a row. A device that only reads is
    # caught, and puts itself back at its next connect.
    method PruneIdleOwn {p devices} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set now [tacky::clock seconds]
        $omemo NoteSeen $accountJid $now
        # The window counts time this device watched, not time it was away
        # (NoteWatching): back after a long absence it would otherwise prune
        # devices used meanwhile. Unknown, nothing is judged.
        if {$AwayFor < 0} return
        $self StoreWatched
        set cutoff [expr {$now - $AwayFor - $::xmpp::client::omemo::OWN_IDLE_DAYS * 86400}]
        set rows [$omemo RowsOf $accountJid]
        set pruned [$self IdlePrunedAt]
        set own $Device
        set taken {}
        foreach dev $devices {
            if {$dev == $own || ![dict exists $rows $dev]} continue
            # Once per list a connection: listed again after that, it is our
            # republish or the device putting itself back.
            if {$p in [dict getdef $OwnIdle $dev {}]} continue
            set row [dict get $rows $dev]
            set alive [expr {max([dict get $row last_active], [dict get $row first_seen])}]
            # A prune this connection (off the other list) is no sign of life.
            if {![dict exists $OwnIdle $dev]} {
                set alive [expr {max($alive, [dict getdef $pruned $dev 0])}]
            }
            if {$alive == 0 || $alive >= $cutoff} continue
            set days [expr {($now - $alive) / 86400}]
            $omemo PruneOwnDevice $dev $p "has not been heard from in $days days"
            dict lappend OwnIdle $dev $p
            lappend taken $dev
        }
        if {[llength $taken]} {
            foreach dev $taken { dict set pruned $dev $now }
            # Prunes older than the window that no list names are forgotten,
            # or the row would grow with every reinstall.
            dict for {dev at} $pruned {
                if {$at < $cutoff} { dict unset pruned $dev }
            }
            catch {$omemo PutText $::xmpp::client::omemo::OWN_MODULE idle $pruned}
        }
    }

    # How long this device was away before this connection, for PruneIdleOwn:
    # from when it was last known connected (StoreWatched) to now, -1 when
    # that was never stored. What our other devices did meanwhile was not seen
    # here.
    method NoteWatching {} {
        set now [tacky::clock seconds]
        if {[catch {$omemo Text $::xmpp::client::omemo::OWN_MODULE watched} at]
                || ![string is wide -strict $at] || $at <= 0} {
            set AwayFor -1
        } else {
            set AwayFor [expr {max(0, $now - $at)}]
        }
        $self StoreWatched
    }

    method StoreWatched {} {
        catch {$omemo PutText $::xmpp::client::omemo::OWN_MODULE watched [tacky::clock seconds]}
    }

    # device -> when PruneIdleOwn last took it off our lists.
    method IdlePrunedAt {} {
        $self KeptDict $::xmpp::client::omemo::OWN_MODULE idle {dev at} {
            expr {[string is integer -strict $dev] && [string is wide -strict $at]}
        }
    }

    # An own device's gone-bundle recheck no longer wanted ({device profile}).
    method OwnGoneDone {key} {
        if {![dict exists $OwnGone $key]} return
        tacky::clock after cancel [dict get $OwnGone $key]
        dict unset OwnGone $key
    }

    method CancelOwnGone {} {
        dict for {key tok} $OwnGone { tacky::clock after cancel $tok }
        set OwnGone [dict create]
        set OwnIdle [dict create]
    }
    # The connection is gone: what was asked of our own bundles, and whom we
    # told of (UnheardOf, a log line once a connection; a send made while the
    # disconnect still runs may write it once more).
    method down {} {
        set OwnChecked {}
        set OwnCheckLeft {}
        set UnheardTold [dict create]
    }

    # The counts that wait for their store, stored now.
    method keep {} {
        if {$UnheardToken eq ""} return
        tacky::clock after cancel $UnheardToken
        $self StoreUnheard
    }

    # A new identity deleted the module's rows, the counts among them.
    method emptied {} {
        set Unheard {}
        set UnheardLoaded 1
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_alive { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
