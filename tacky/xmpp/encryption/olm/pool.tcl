if 0 {
    tacky_matrix_pool - our one-time keys on our node, for others to begin an
    Olm session with (megolm-0 4.1): the part `pool`.

    A key may be taken once, so there is a pool only where a claim service
    hands its keys out one by one: our server's, or the one it lists. Which
    it is, is chosen once a stream (ChooseClaim), on certain answers alone; a
    pool that nobody takes from goes from the node (PoolLeave), one that
    another service had is replaced whole before a key is published
    (PoolReplace).

    The face:
      start, stop            the stream came, went
      OnOwnInfo, OnServices      what our server says of itself, what it lists
      OnClaimed STANZA NODE  a <claimed/> message; 1 when it is our service's
      PoolUsedOps PUB        the op that remembers a key a message used, and
      PoolUsed PUB           its item retracted, once that is stored
      busy                   1 while keys of ours are on their way

    What it holds to: a key is stored as given out before it goes out, one
    named used or handed out is retracted and never published again, at most
    POOL_PER_DAY new ones a day whatever a service says; a notice counts from
    our own claim service alone, of a key of this device alone.

    In the store: the row `pool` (rows.tcl's head).
}

tacky::type tacky_matrix_pool {
    option -client -readonly yes
    option -matrix -readonly yes
    option -rows -readonly yes
    option -olmdevice -readonly yes

    variable client
    # The facade (matrix.tcl): everything of the module this part does not own.
    variable matrix
    # The module's rows (rows.tcl).
    variable olmrows
    # The part `device`.
    variable olmdevice

    # 1 between start and stop.
    variable Live 0
    # 1 while the pool is read, or keys of it are on their way.
    variable Uploading 0
    # How many answers of a round are still to come, and 1 while none of
    # them was an error (else the error).
    variable PoolLeft 0
    variable PoolOk 1
    # 1 while the pool is being filled to OTK_TARGET (it fell under
    # OTK_LOW); the pause before the next few keys.
    variable PoolFilling 0
    variable PoolTimer ""
    # The session's claim service (megolm-0 §4.1): whether our server's
    # disco#info has the feature ("" until it answered), the listed entity
    # that would be it and 1 once the walk that finds it is in, 1 while the
    # domain is asked, 1 once chosen, and the choice (`server`, a JID, "").
    variable OwnClaim ""
    variable ListedClaim ""
    variable ClaimWalked 0
    variable ClaimAsking 0
    variable ClaimChosen 0
    variable ClaimAt ""
    # Our pool as this session knows it: 1 once read, its keys (key id
    # without the algorithm -> public key), those retracted this session;
    # and the session's number, which an answer from the last one lacks.
    variable PoolSeen 0
    variable PoolKeys {}
    variable PoolGone {}
    variable PoolGen 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set olmrows $options(-rows)
        set olmdevice $options(-olmdevice)
    }

    destructor {
        if {$PoolTimer ne ""} { tacky::clock after cancel $PoolTimer }
    }

    method start {} {
        set Live 1
        incr PoolGen
        # What the last session was to do for its pool: a link the session
        # makes again by itself says no <Disconnect>, which cancels it.
        if {$PoolTimer ne ""} { tacky::clock after cancel $PoolTimer }
        set PoolTimer ""
        set Uploading 0
        set PoolFilling 0
        set OwnClaim ""
        set ListedClaim ""
        set ClaimWalked 0
        set ClaimAsking 0
        set ClaimChosen 0
        set ClaimAt ""
        set PoolSeen 0
        set PoolKeys [dict create]
        set PoolGone [dict create]
    }
    method stop {} {
        set Live 0
        if {$PoolTimer ne ""} { tacky::clock after cancel $PoolTimer; set PoolTimer "" }
        set PoolFilling 0
    }

    method busy {} { return $Uploading }

    # Our account's disco#info. One that did not come (-pep unknown) says
    # nothing of the server, so nothing is chosen on it.
    method OnOwnInfo {args} {
        if {[dict getdef $args -pep unknown] ne "unknown"} {
            set OwnClaim [expr {$::tacky::xmpp::megolm::F_CLAIM in [dict getdef $args -features {}]}]
        }
        $self ChooseClaim
    }

    # The server's services, as the search module's walk found them (the
    # same walk every <Ready> starts): the claim service it lists (megolm-0
    # §4.1; ChooseClaim).
    method OnServices {args} {
        set ListedClaim [lindex [::tacky::xmpp::megolm::claim_order [lmap svc [dict getdef $args -services {}] {
            if {$::tacky::xmpp::megolm::F_CLAIM ni [dict getdef $svc features {}]
                || [catch {jid norm [dict get $svc jid]} j]} continue
            set j
        }]] 0]
        set ClaimWalked 1
        $self ChooseClaim
    }

    method ChooseClaim {} {
        if {$ClaimChosen || !$Live || ![$matrix Enabled] || [$olmdevice Acc] eq ""} return
        if {$OwnClaim eq "1"} { $self TakeClaimService server; return }
        if {$OwnClaim eq "" || !$ClaimWalked} return
        if {$ListedClaim eq ""} { $self TakeClaimService ""; return }
        # The server's own word once more, of its domain: a listed service
        # looks for the feature there, and the server's claim always wins.
        if {$ClaimAsking} return
        set ClaimAsking 1
        ::tacky::disco::ask $client [jid domain [$client bare]] [mymethod OnDomainClaim $PoolGen]
    }

    method OnDomainClaim {gen stanza} {
        if {$gen != $PoolGen || $ClaimChosen} return
        set ClaimAsking 0
        if {!$Live || ![$matrix Enabled] || [$olmdevice Acc] eq ""} return
        if {[xsearch $stanza -get @type] eq "result"} {
            set has [expr {$::tacky::xmpp::megolm::F_CLAIM in [xsearch $stanza query feature -gather @var]}]
        } elseif {[lindex [$matrix ErrorOf $stanza] 0] in {service-unavailable feature-not-implemented item-not-found}} {
            set has 0
        } else {
            jlog inform "matrix: the server did not describe itself; no claim service is chosen this session"
            return
        }
        $self TakeClaimService [if {$has} {string cat "server"} else {string cat $ListedClaim}]
    }

    # The session's claim service: `server`, a listed service's JID or "".
    # A listed one is asked which of our keys it handed out (AskClaimed),
    # then the pool is counted. The choice is kept in the `pool` row.
    method TakeClaimService {svc} {
        set ClaimChosen 1
        set ClaimAt $svc
        set row [$olmrows Get pool]
        set last [dict getdef $row service ""]
        if {$last ne $svc} {
            jlog inform "matrix: the account's claim service is [if {$svc eq ""} {string cat "none"} else {string cat $svc}][if {$last ne ""} {string cat " (was $last)"}]"
            dict set row service $svc
            dict set row asked 0
            # A listed service has the pool from here on, whatever comes
            # after it, until the pool is replaced (PoolReplace).
            if {$svc ni {"" server} && [dict getdef $row had ""] eq ""} { dict set row had $svc }
            if {$svc ne ""} { dict unset row left }
            $olmrows Put pool $row
        }
        if {$svc eq ""} {
            if {![dict getdef $row left 0] && ([dict size $row] || [llength [$olmrows A retired {}]])} {
                set PoolTimer [tacky::clock after $::tacky::xmpp::client::matrix::POOL_LEAVE_MS [mymethod PoolLeave]]
            }
            return
        }
        if {$svc eq "server"} { $self PoolCheck; return }
        $self AskClaimed
    }

    # The listed service asked which keys it handed out: what a notice we
    # missed said, and, of a service that has no record of us, the start of
    # one. It counts everything then in the pool as handed out, so a service
    # new to us is asked before any key is published for it.
    method AskClaimed {} {
        if {$PoolTimer ne ""} { tacky::clock after cancel $PoolTimer }
        set PoolTimer ""
        if {!$Live || $ClaimAt in {"" server}} return
        $matrix Iq get $ClaimAt [j claimed -ns $::tacky::xmpp::client::matrix::NSM -device [$olmrows OwnDevice]] \
            [mymethod OnClaimedList $PoolGen]
    }

    method OnClaimedList {gen verdict answer} {
        if {$gen != $PoolGen} return
        if {$verdict eq "ok"} {
            $self PoolHandedOut [xsearch $answer claimed -ns $::tacky::xmpp::client::matrix::NSM -get node] 1
            set row [$olmrows Get pool]
            if {![dict getdef $row asked 0]} {
                dict set row asked 1
                $olmrows Put pool $row
            }
        } else {
            jlog inform "matrix: $ClaimAt did not say which one-time keys it handed out: [ErrorText $answer]"
            # Never answered yet: no pool for it until it has.
            if {![dict getdef [$olmrows Get pool] asked 0]} {
                if {$Live && $PoolTimer eq ""} {
                    set PoolTimer [tacky::clock after $::tacky::xmpp::client::matrix::CLAIMED_RETRY_MS [mymethod AskClaimed]]
                }
                return
            }
        }
        $self PoolCheck
    }

    # A <claimed/> message: 1 when it is our claim service's, whose JID our
    # own server stamps. Anyone else's (a room's, an occupant's, another
    # account's, an unrelated entity's, a carbon of a real one) is 0 and
    # changes nothing. One before the choice is made is not taken either:
    # the choice asks for the same list.
    method OnClaimed {stanza claimed} {
        if {!$ClaimChosen || $ClaimAt in {"" server} || !$Live || ![$matrix Enabled]} { return 0 }
        if {[xsearch $stanza -get @type] in {error groupchat}} { return 0 }
        if {![catch {$client IsCarbon} carbon] && $carbon ne ""} { return 0 }
        if {[catch {jid norm [xsearch $stanza -get @from]} from] || $from ne $ClaimAt} { return 0 }
        set to [xsearch $stanza -get @to]
        if {$to ne "" && ([catch {jid norm [jid bare $to]} tb] || $tb ne [$client bare])} { return 0 }
        $self PoolHandedOut $claimed
        $self PoolLow
        return 1
    }

    # The <key id/> children of CLAIMED that are this device's: retracted.
    # ASKED 1: the answer to our own question, whose keys are this device's
    # with no name on them. The private halves stay (the Olm account keeps
    # them), as a session made with one is still to come.
    method PoolHandedOut {claimed {asked 0}} {
        if {$claimed eq ""} return
        set own [$olmrows OwnDevice]
        set n 0
        foreach k [xsearch $claimed key] {
            set of [xsearch $k -get @device]
            if {$of ne $own && !($asked && $of eq "")} continue
            if {![regexp {^signed_curve25519:(.+)$} [xsearch $k -get @id] -> short]} continue
            if {[incr n] > $::tacky::xmpp::client::matrix::POOL_NAMED_MAX} break
            if {$PoolSeen && ![dict exists $PoolKeys $short]} continue
            $self PoolRetract $short
        }
    }

    # Our pool item of key SHORT retracted, once a session. PUB: the key,
    # when a pre-key message used it, forgotten from the `pool` row's used
    # keys once the item is gone.
    method PoolRetract {short {pub ""}} {
        if {[dict exists $PoolGone $short]} return
        dict set PoolGone $short 1
        dict unset PoolKeys $short
        $self PoolItemGone [$olmrows OwnDevice].$short [mymethod OnPoolRetracted $PoolGen $short $pub]
    }

    method PoolItemGone {id cmd} {
        $matrix Iq set [$client bare] [j pubsub -ns http://jabber.org/protocol/pubsub {
            j retract -node $::tacky::xmpp::megolm::NS_OTK { j item -id $id }
        }] $cmd
    }

    method OnPoolRetracted {gen short pub verdict answer} {
        if {$verdict ne "ok" && [lindex $answer 0] ne "item-not-found"} {
            jlog inform "matrix: the used one-time key $short was not retracted: [ErrorText $answer]"
            if {$gen == $PoolGen} { dict unset PoolGone $short }
            return
        }
        if {$pub ne ""} { $self PoolForget [list $pub] }
    }

    # Keys taken out of the `pool` row's used ones.
    method PoolForget {pubs} {
        set row [$olmrows Get pool]
        set used [dict getdef $row used {}]
        set left [lmap p $used { if {$p in $pubs} continue; set p }]
        if {$left eq $used} return
        dict set row used $left
        $olmrows Put pool $row
    }

    # A pre-key message used our one-time key PUB: the op that remembers
    # it with the session it made, until its pool item is known to be gone
    # ({} for a key that is in no pool: a live claim's, the fallback key).
    method PoolUsedOps {pub} {
        if {$pub eq "" || ![$olmrows Has pool]} { return {} }
        if {$PoolSeen && $pub ni [dict values $PoolKeys]} { return {} }
        set row [$olmrows Get pool]
        set used [dict getdef $row used {}]
        if {$pub in $used} { return {} }
        dict set row used [lrange [linsert $used end $pub] end-[expr {$::tacky::xmpp::client::matrix::POOL_NAMED_MAX - 1}] end]
        list [$olmrows PutOp pool $row]
    }

    # And its item retracted, now when the pool was read this session, else
    # when it is (OnPool).
    method PoolUsed {pub} {
        if {$pub eq "" || !$Live || !$PoolSeen} return
        dict for {short p} $PoolKeys {
            if {$p ne $pub} continue
            $self PoolRetract $short $pub
            $self PoolLow
            return
        }
    }

    # The pool topped up when what we know to be left is under OTK_LOW
    # (while the next round, or the day's end, is not waited for already).
    method PoolLow {} {
        if {$PoolSeen && $PoolTimer eq ""
                && [dict size $PoolKeys] < $::tacky::xmpp::client::matrix::OTK_LOW} { $self PoolCheck }
    }

    # The pool counted, and topped up to OTK_TARGET when under OTK_LOW,
    # POOL_BATCH keys at a time, POOL_PAUSE_MS between (each round counts
    # again: what was claimed meanwhile is made up for).
    method PoolCheck {} {
        # A listed service that never answered us has no pool yet, and the
        # timer is the next question's (AskClaimed).
        if {$ClaimAt ni {"" server} && ![dict getdef [$olmrows Get pool] asked 0]} return
        if {$PoolTimer ne ""} { tacky::clock after cancel $PoolTimer }
        set PoolTimer ""
        if {!$Live || $Uploading || $ClaimAt eq "" || [$olmrows OwnDevice] eq ""} return
        if {[$matrix WaitsBehind [mymethod PoolCheck]]} return
        set Uploading 1
        $matrix Iq get [$client bare] [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $::tacky::xmpp::megolm::NS_OTK
        }] [mymethod OnPool $PoolGen]
    }

    method OnPool {gen verdict answer} {
        if {$gen != $PoolGen} return
        set Uploading 0
        if {$verdict ne "ok" && [lindex $answer 0] ne "item-not-found"} {
            jlog inform "matrix: the one-time-key pool was not read: [ErrorText $answer]"
            return
        }
        set dev [$olmrows OwnDevice]
        set used [dict getdef [$olmrows Get pool] used {}]
        set retired [$olmrows A retired {}]
        set had [dict getdef [$olmrows Get pool] had ""]
        set replace [expr {$had ne "" && $had ne $ClaimAt}]
        set old {}
        set keys [dict create]
        set spent [dict create]
        if {$verdict eq "ok"} {
            foreach item [xsearch $answer pubsub items item] {
                set id [xsearch $item -get @id]
                set dot [string first . $id]
                set of [string range $id 0 $dot-1]
                set short [string range $id $dot+1 end]
                if {$of ne $dev} {
                    # A device id this one had before (megolm-0 §1.2): that
                    # device is gone, and its items with it.
                    if {$of ne "" && $of in $retired} { $self PoolItemGone $id ::tacky_matrix::Ignore }
                    continue
                }
                if {$replace} { lappend old $short; continue }
                if {[dict exists $PoolGone $short]} continue
                set pub [dict getdef $PoolKeys $short ""]
                if {$pub eq ""} {
                    catch {set pub [::tacky::xmpp::matrix::jval \
                        [::tacky::xmpp::matrix::jparse [xsearch $item key -get body]] key]}
                }
                if {$pub ne "" && $pub in $used} {
                    dict set spent $short $pub
                } else {
                    dict set keys $short $pub
                }
            }
        }
        set PoolKeys $keys
        set PoolSeen 1
        if {$replace} {
            if {[llength $old]} { $self PoolReplace $old; return }
            $self PoolReplaced
        }
        # Used keys that have no item here any more need no retraction.
        $self PoolForget [lmap p $used { if {$p in [dict values $spent]} continue; set p }]
        dict for {short pub} $spent { $self PoolRetract $short $pub }
        set have [dict size $PoolKeys]
        if {$have >= $::tacky::xmpp::client::matrix::OTK_TARGET
                || (!$PoolFilling && $have >= $::tacky::xmpp::client::matrix::OTK_LOW)} {
            set PoolFilling 0
            return
        }
        set PoolFilling 1
        set need [expr {$::tacky::xmpp::client::matrix::OTK_TARGET - $have}]
        set max [::tacky::olm account max_one_time_keys [$olmdevice Acc]]
        if {$need > $max} { set need $max }
        if {$need > $::tacky::xmpp::client::matrix::POOL_BATCH} { set need $::tacky::xmpp::client::matrix::POOL_BATCH }
        # No more than POOL_PER_DAY new keys in any 24 hours, over restarts
        # too: past that the filling goes on when the oldest are a day old.
        set now [tacky::clock milliseconds]
        set sent [$self PoolSent $now]
        set room $::tacky::xmpp::client::matrix::POOL_PER_DAY
        foreach {at n} $sent { incr room -$n }
        if {$room <= 0} {
            jlog inform "matrix: $::tacky::xmpp::client::matrix::POOL_PER_DAY one-time keys published in a day; the pool waits"
            set PoolTimer [tacky::clock after [expr {[lindex $sent 0] + 86400000 - $now + 1000}] [mymethod PoolCheck]]
            return
        }
        if {$need > $room} { set need $room }
        # Keys of ours still unpublished (a live claim's in flight) are not
        # the pool's: only what is made here goes there.
        if {[llength [::tacky::olm account one_time_keys [$olmdevice Acc]]]} return
        ::tacky::olm account generate_one_time_keys [$olmdevice Acc] $need
        set otks [::tacky::xmpp::matrix::one_time_keys_json [$olmdevice Acc] [$olmrows OwnMxid] $dev]
        set ns $::tacky::xmpp::client::matrix::NSM
        set ids [::tacky::xmpp::matrix::jkeys $otks]
        if {![llength $ids]} return
        # Spoken for and stored before they go out: one the server took in
        # must never be handed out again by a live claim, nor its id be made
        # again for another key by a device that died before the answer.
        ::tacky::olm account mark_published [$olmdevice Acc]
        # The day's count goes with it (PoolSent).
        set row [$olmrows Get pool]
        dict set row sent [linsert $sent end $now [llength $ids]]
        $olmrows commit [list [$olmdevice AccountOp] [$olmrows PutOp pool $row]]
        set Uploading 1
        set PoolLeft [llength $ids]
        set PoolOk 1
        foreach id $ids {
            set short [string range $id [string length signed_curve25519:] end]
            set obj [::tacky::xmpp::matrix::jget $otks $id]
            dict set PoolKeys $short [::tacky::xmpp::matrix::jval $obj key]
            $client pubsub publishItem $::tacky::xmpp::megolm::NS_OTK [j item -id $dev.$short {
                j key -ns $ns -device $dev -id $id -body [::tacky::xmpp::matrix::jtext $obj]
            }] {pubsub#access_model open pubsub#persist_items true pubsub#max_items max} \
                [mymethod OnPoolPublished $PoolGen]
        }
    }

    # A listed service had this pool and another claim service has it now:
    # the last one may have handed out any of the items SHORTS with its
    # notice lost, and the new one would hand them out again. All of them
    # retracted, and only when every retraction is answered is a key
    # published (the pool counted again).
    method PoolReplace {shorts} {
        jlog inform "matrix: the one-time-key pool another claim service had is replaced"
        set Uploading 1
        set PoolLeft [llength $shorts]
        set PoolOk 1
        foreach short $shorts {
            dict set PoolGone $short 1
            $self PoolItemGone [$olmrows OwnDevice].$short [mymethod OnPoolOldGone $PoolGen]
        }
    }

    method OnPoolOldGone {gen verdict answer} {
        if {$gen != $PoolGen} return
        if {$verdict ne "ok" && [lindex $answer 0] ne "item-not-found"} { set PoolOk $answer }
        if {[incr PoolLeft -1] > 0} return
        set Uploading 0
        if {$PoolOk ne "1"} {
            jlog warn "matrix: the last claim service's one-time keys were not all retracted, none is published yet: [ErrorText $PoolOk]"
            if {$Live && $PoolTimer eq ""} {
                set PoolTimer [tacky::clock after $::tacky::xmpp::client::matrix::CLAIMED_RETRY_MS [mymethod PoolCheck]]
            }
            return
        }
        $self PoolReplaced
        $self PoolCheck
    }

    # No service takes from our pool (TakeClaimService ""): it goes from the
    # node, once, a few items at a time, and nothing is published until there
    # is a service again. Only where that is certain: the server's domain says
    # it has no claim, and the listed service the pool was for is not one that
    # merely did not answer (search Unsaid). A link lost, or a retraction
    # refused, on the way: the next session goes on with what the node still
    # has. The private halves stay, as those of any published key.
    method PoolLeave {} {
        set PoolTimer ""
        if {!$Live || $ClaimAt ne "" || !$ClaimChosen || [$olmrows OwnDevice] eq ""} return
        set had [dict getdef [$olmrows Get pool] had ""]
        if {$had ne "" && ([catch {$client search Unsaid $had} open] || $open)} return
        ::tacky::disco::ask $client [jid domain [$client bare]] [mymethod OnLeaveDomain $PoolGen]
    }

    method OnLeaveDomain {gen stanza} {
        if {$gen != $PoolGen || [xsearch $stanza -get @type] ne "result"
                || $::tacky::xmpp::megolm::F_CLAIM in [xsearch $stanza query feature -gather @var]} return
        $matrix Iq get [$client bare] [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $::tacky::xmpp::megolm::NS_OTK
        }] [mymethod OnLeavePool $gen]
    }

    method OnLeavePool {gen verdict answer} {
        if {$gen != $PoolGen} return
        set ids {}
        if {$verdict eq "ok"} {
            set mine [linsert [$olmrows A retired {}] 0 [$olmrows OwnDevice]]
            foreach item [xsearch $answer pubsub items item] {
                set id [xsearch $item -get @id]
                if {[string range $id 0 [string first . $id]-1] in $mine} { lappend ids $id }
            }
        } elseif {[lindex $answer 0] ne "item-not-found"} {
            return
        }
        if {[llength $ids]} { jlog inform "matrix: no claim service: [llength $ids] one-time key(s) taken off the node" }
        $self LeaveNext $gen $ids
    }

    method LeaveNext {gen ids} {
        set PoolTimer ""
        if {$gen != $PoolGen || !$Live} return
        if {![llength $ids]} {
            # `had` and the used keys spoke of items that are gone.
            set row [dict remove [$olmrows Get pool] had used]
            dict set row left 1
            $olmrows Put pool $row
            return
        }
        set n $::tacky::xmpp::client::matrix::POOL_BATCH
        set now [lrange $ids 0 $n-1]
        set PoolLeft [llength $now]
        set PoolOk 1
        foreach id $now { $self PoolItemGone $id [mymethod OnLeft $gen [lrange $ids $n end]] }
    }

    method OnLeft {gen rest verdict answer} {
        if {$gen != $PoolGen} return
        if {$verdict ne "ok" && [lindex $answer 0] ne "item-not-found"} { set PoolOk $answer }
        if {[incr PoolLeft -1] > 0} return
        if {$PoolOk ne "1"} {
            jlog inform "matrix: a one-time key was not taken off the node, tried again next session: [ErrorText $PoolOk]"
            return
        }
        set PoolTimer [tacky::clock after $::tacky::xmpp::client::matrix::POOL_PAUSE_MS [mymethod LeaveNext $gen $rest]]
    }

    # The pool holds nothing the last service saw: it is this one's.
    method PoolReplaced {} {
        set row [$olmrows Get pool]
        dict set row had [if {$ClaimAt eq "server"} {string cat ""} else {string cat $ClaimAt}]
        $olmrows Put pool $row
    }

    # {ms count ...} of the keys published in the last 24 hours, oldest
    # first. One stamped in the future (the clock was put back) counts from
    # now, and is stored so: it holds the pool for a day at most.
    method PoolSent {now} {
        set out {}
        set moved 0
        set row [$olmrows Get pool]
        foreach {at n} [dict getdef $row sent {}] {
            if {$now - $at >= 86400000} continue
            if {$at > $now} { set at $now; set moved 1 }
            lappend out $at $n
        }
        if {$moved} {
            dict set row sent $out
            $olmrows Put pool $row
        }
        return $out
    }

    method OnPoolPublished {gen stanza} {
        if {$gen != $PoolGen} return
        if {[xsearch $stanza -get @type] ne "result"} { set PoolOk 0 }
        if {[incr PoolLeft -1] > 0} return
        set Uploading 0
        # The next few after a pause; a round that failed ends the filling
        # until the next connect.
        if {!$PoolOk} {
            jlog warn "matrix: the one-time-key pool was not published whole: [ErrorText [$matrix ErrorOf $stanza]]"
            set PoolFilling 0
            return
        }
        if {$PoolFilling && $Live && $PoolTimer eq ""} {
            set PoolTimer [tacky::clock after $::tacky::xmpp::client::matrix::POOL_PAUSE_MS [mymethod PoolCheck]]
        }
    }
}
namespace eval ::tacky_matrix_pool { namespace path [list ::tacky_matrix {*}[namespace path]] }
