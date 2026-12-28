if 0 {
    tacky_omemo_spent - spent pre-keys, and what waits for the end of an
    archive walk: the OMEMO module's part `spent`.

    A one-time pre-key a key exchange used is held a while, since another
    sender may have picked the same one from the same bundle: until its
    deadline (SPENT_GRACE_MS), for as long as a bundle of ours on the server
    still offers it, and through the account's own archive walk. Then its
    secret is wiped.

    A page of old messages makes one republish, and one heal or heartbeat a
    device and profile, not one a message: they wait for the query's or the
    walk's end, and over a restart (module omemo_own, held).

    The checks it keeps: a live exchange that would push a held pre-key past
    the store's cap out is told so (SpentRoom, SpentLost); a new identity's
    spent pre-keys start anew (SpentClosed).
}

tacky::type tacky_omemo_spent {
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
        if {$SpentGraceToken ne ""} { tacky::clock after cancel $SpentGraceToken }
        if {$SpentNoteToken ne ""} { tacky::clock after cancel $SpentNoteToken }
    }

    # During an archive query the side effects of decrypts are held until
    # mam:<QueryEnd>, so a page of old pre-key messages makes one republish,
    # and one heal or heartbeat per device and profile, not one per message.
    # During the account's catch-up walk (message <CatchupStarted> to
    # <CatchupDone> for the account archive, -jid "") they are held until the
    # walk settles, not each page's end: XEP-0384 postpones what a key
    # exchange read during a catch-up does "until after the catch-up is
    # completed", and a heartbeat per 250-result page would go to the
    # archive and back to every device's next catch-up (Walking).
    variable mamHadOmemo 0

    # The timer that wipes the pre-keys held after a key exchange read
    # outside the account walk (SpentGrace), "" when none is armed; each
    # held pre-key's deadline (id -> ms), and the `after idle` that notes
    # the deadline of the one an exchange just spent (NoteSpent).
    variable SpentGraceToken ""
    variable SpentDue {}
    variable SpentNoteToken ""
    # The pre-keys held for the account walk as a live key exchange was read
    # in it, until NoteSpent.
    variable WalkHeld {}
    variable PostponedRepublish 0
    variable PostponedHeals {}
    variable PostponedBeats {}

    # Spent pre-keys a published bundle of ours may still offer: id -> the
    # profiles whose bundle has not been put up without it yet. They are
    # held whatever their deadline until it has (SpentPublished).
    variable Unpub {}

    # The spent pre-keys were of the keys that are gone.
    method SpentClosed {} {
        set Unpub {}
        set WalkHeld {}
        set SpentDue {}
    }

    # XEP-0384 §6: a one-time pre-key a key exchange read in the account's
    # catch-up uses leaves the bundle, but its secret is held until the
    # walk settles, so another sender's key exchange made against the same
    # bundle with the same pre-key (each picks one at random: BundleOpts)
    # still opens when the walk comes to it; else the second sender's whole
    # backlog would read as crypto. Released, the held ones are wiped; a
    # record kept while held keeps them until then (ratchet).
    method HoldSpentPrekeys {on} {
        if {![$omemo IdentityLoaded]} return
        if {[catch {tacky::omemo::ratchet store hold_spent_prekeys [$omemo RatchetStore] $on} r]} {
            jlog warn "OMEMO: spent pre-keys not [expr {$on ? "held" : "released"}]: $r"
            return
        }
        if {[dict get $r changed]} { $omemo Commit [$omemo KeyOps] }
    }

    # A key exchange is about to be read outside the account walk (live, or
    # a room's archive): the pre-key it spends is held (XEP-0384 §6, as in
    # the walk) for SPENT_GRACE_MS from then, its own deadline, and then
    # wiped (ExpireSpent). Two members' first messages into a room drew
    # one of a third member's pre-keys from the same bundle: the second
    # read PREKEY, unreadable, until 1.3.0-rc9. A held pre-key opens only
    # for a new base key (the store notes each one: a replay is STATE), and
    # the store holds MAX_SPENT_PREKEYS (100) at most, the oldest wiped first.
    #
    # Inside the walk the walk holds it. A live one's ($live) gets its
    # deadline there too: our bundle on the server still offers the
    # pre-key when the walk settles, and what another sender draws from it
    # then must open (a new device's bundle has FIRST_PREKEYS of them, and
    # its first messages come during its first walk).
    method SpentGrace {{live 0}} {
        if {![$omemo IdentityLoaded]} return
        if {[$omemo Walking]} {
            if {!$live} return
            if {$SpentNoteToken eq ""} {
                catch {set WalkHeld [tacky::omemo::ratchet store spent_prekeys [$omemo RatchetStore]]}
            }
        } else {
            $self HoldSpentPrekeys 1
        }
        if {$SpentNoteToken eq ""} {
            set SpentNoteToken [tacky::clock after idle [mymethod NoteSpent]]
        }
    }

    # The pre-keys held that have no deadline yet (the one an exchange just
    # spent; one held from before a restart) get theirs; none moves. Each
    # is on our published bundles until they are put up again (Unpub), and
    # held until then whatever its deadline (SpentPublished). Not those an
    # account walk held before a live one was read in it (WalkHeld): they go
    # as it settles.
    method NoteSpent {} {
        set SpentNoteToken ""
        set before $WalkHeld
        set WalkHeld {}
        if {![$omemo IdentityLoaded] || [catch {tacky::omemo::ratchet store spent_prekeys [$omemo RatchetStore]} ids]} return
        set due [expr {[tacky::clock milliseconds] + $::xmpp::client::omemo::SPENT_GRACE_MS}]
        set keep [dict create]
        foreach id $ids {
            if {![dict exists $SpentDue $id] && $id in $before} continue
            if {![dict exists $SpentDue $id]} { dict set Unpub $id $::xmpp::client::omemo::PROFILES }
            dict set keep $id [dict getdef $SpentDue $id $due]
        }
        set SpentDue $keep
        set Unpub [dict filter $Unpub script {id left} { dict exists $keep $id }]
        $self ArmSpentExpiry
        if {[dict size $Unpub] >= $::xmpp::client::omemo::SPENT_FULL_UNPUB} {
            $omemo RepublishNow [dict size $Unpub]
        }
    }

    # Before a live key exchange is read: the store holds SPENT_MAX spent
    # pre-keys at most and wipes its oldest to hold another, which may be
    # one a published bundle still offers (Unpub) and another sender drew.
    # At the cap the oldest held one that no bundle offers any longer (its
    # deadline set, not in Unpub) is wiped first. Answers the held ids
    # that must stay (Unpub, or spent so lately NoteSpent has not seen
    # them), for Unwrap to check the read against (SpentLost).
    method SpentRoom {} {
        if {[catch {tacky::omemo::ratchet store spent_prekeys [$omemo RatchetStore]} ids]} { return {} }
        set kept [lmap id $ids {
            if {[dict exists $SpentDue $id] && ![dict exists $Unpub $id]} continue
            set id
        }]
        if {[llength $ids] < $::xmpp::client::omemo::SPENT_MAX} { return $kept }
        foreach id $ids {
            if {$id in $kept} continue
            if {![catch {tacky::omemo::ratchet store wipe_spent_prekey [$omemo RatchetStore] $id} w] && $w} {
                dict unset SpentDue $id
                $omemo Commit [$omemo KeyOps]
            }
            break
        }
        return $kept
    }

    # Whether the read just made pushed out of the store a held pre-key
    # SpentRoom said must stay ($kept).
    method SpentLost {kept} {
        if {![llength $kept] || [catch {tacky::omemo::ratchet store spent_prekeys [$omemo RatchetStore]} ids]} { return 0 }
        foreach id $kept {
            if {$id ni $ids} { return 1 }
        }
        return 0
    }

    # Our $p bundle is on the server without the pre-keys $ids, spent
    # before it was built (AfterFetchOwnBundle): one no published bundle
    # offers any longer is held SPENT_GRACE_MS from now, if its own
    # deadline is sooner, for a key exchange drawn from the bundle before
    # (BUNDLE_MAX_AGE_MS, the message's way here), and then wiped.
    method SpentPublished {p ids} {
        set due [expr {[tacky::clock milliseconds] + $::xmpp::client::omemo::SPENT_GRACE_MS}]
        foreach id $ids {
            if {![dict exists $Unpub $id]} continue
            set left [lsearch -all -inline -not -exact [dict get $Unpub $id] $p]
            if {[llength $left]} {
                dict set Unpub $id $left
                continue
            }
            dict unset Unpub $id
            if {[dict exists $SpentDue $id]} {
                dict set SpentDue $id [expr {max([dict get $SpentDue $id], $due)}]
            }
        }
        $self ArmSpentExpiry
    }

    # The next deadline of a held pre-key no published bundle offers.
    method ArmSpentExpiry {} {
        if {$SpentGraceToken ne ""} { tacky::clock after cancel $SpentGraceToken }
        set SpentGraceToken ""
        set dues [dict values [dict filter $SpentDue script {id due} { expr {![dict exists $Unpub $id]} }]]
        if {![llength $dues]} return
        set next [tcl::mathfunc::min {*}$dues]
        set SpentGraceToken [tacky::clock after [expr {max(0, $next - [tacky::clock milliseconds])}] \
            [mymethod SpentGraceOver]]
    }

    method SpentGraceOver {} {
        set SpentGraceToken ""
        # The walk's settle wipes them (OnCatchupDone).
        if {[$omemo Walking]} return
        $self ExpireSpent
    }

    # Every held pre-key whose deadline passed, or that has none (held for
    # a walk now settled), wiped, unless a published bundle of ours may
    # still offer it (Unpub); the hold ends with the last of them.
    method ExpireSpent {} {
        if {![$omemo IdentityLoaded]} return
        # One spent this moment gets its deadline first.
        if {$SpentNoteToken ne ""} {
            tacky::clock after cancel $SpentNoteToken
            $self NoteSpent
        }
        if {[catch {tacky::omemo::ratchet store spent_prekeys [$omemo RatchetStore]} ids]} {
            set SpentDue {}
            set Unpub {}
            $self HoldSpentPrekeys 0
            return
        }
        set now [tacky::clock milliseconds]
        set keep [dict create]
        set changed 0
        foreach id $ids {
            set due [dict getdef $SpentDue $id ""]
            if {$due ne "" && ($due > $now || [dict exists $Unpub $id])} {
                dict set keep $id $due
                continue
            }
            if {![catch {tacky::omemo::ratchet store wipe_spent_prekey [$omemo RatchetStore] $id} w] && $w} { set changed 1 }
        }
        set SpentDue $keep
        set Unpub [dict filter $Unpub script {id left} { dict exists $keep $id }]
        if {![dict size $keep]} {
            $self HoldSpentPrekeys 0
        }
        if {$changed} { $omemo Commit [$omemo KeyOps] }
        $self ArmSpentExpiry
    }

    method OnMamQueryEnd {args} {
        if {[$omemo Walking]} return
        $self FlushPostponed
    }

    # A heal or heartbeat held for the walk's end, kept in the store too
    # (OWN_MODULE held): a drop or the app's end before the walk settles
    # must not lose it, since the ratchet says a
    # heartbeat is due once per ratchet key and would not say it again for
    # that key. OnDisconnect keeps the held ones; the next connection's
    # settle sends them, and a fresh start reads them back (LoadHeld).
    # A held beat's value is 1 for a heartbeat, 2 for the answer to a key
    # exchange (stored for the sender's archive, Heartbeat); the higher
    # stays.
    method Postpone {var key {val 1}} {
        if {[dict getdef [set $var] $key 0] >= $val} return
        dict set $var $key $val
        $self StoreHeld
    }

    method StoreHeld {} {
        if {![dict size $PostponedHeals] && ![dict size $PostponedBeats]} {
            catch {$omemo DeleteRows $::xmpp::client::omemo::OWN_MODULE held}
            return
        }
        set beats [dict keys [dict filter $PostponedBeats value 1]]
        set answers [dict keys [dict filter $PostponedBeats value 2]]
        catch {$omemo PutText $::xmpp::client::omemo::OWN_MODULE held \
            [dict create heals [dict keys $PostponedHeals] beats $beats answers $answers]}
    }

    method LoadHeld {} {
        if {[catch {$omemo Text $::xmpp::client::omemo::OWN_MODULE held} v]
                || $v eq "" || [catch {dict size $v}]} return
        foreach {k var val} {heals PostponedHeals 1 beats PostponedBeats 1 answers PostponedBeats 2} {
            foreach key [dict getdef $v $k {}] {
                if {[llength $key] == 3} { dict set $var $key $val }
            }
        }
    }

    method FlushPostponed {} {
        # Offline (a walk settled by its drop): kept for the next settle.
        if {![$omemo Online]} return
        if {!$mamHadOmemo && ![dict size $PostponedHeals] && ![dict size $PostponedBeats]} return
        set mamHadOmemo 0
        if {$PostponedRepublish} {
            set PostponedRepublish 0
            foreach p $::xmpp::client::omemo::PROFILES { $omemo PublishBundle $p }
        }
        set heals $PostponedHeals
        set PostponedHeals [dict create]
        foreach key [dict keys $heals] {
            lassign $key jid dev p
            $omemo Heal $jid $dev $p
        }
        set beats $PostponedBeats
        set PostponedBeats [dict create]
        if {[dict size $heals] || [dict size $beats]} { $self StoreHeld }
        dict for {key val} $beats {
            lassign $key jid dev p
            $omemo Heartbeat $jid $dev $p [expr {$val == 2}]
        }
    }
    # The spent pre-keys the $p bundle built now leaves out (SpentPublished
    # once it is up); one spent after this is still on it.
    method unpublished {p} {
        if {$SpentNoteToken ne ""} {
            tacky::clock after cancel $SpentNoteToken
            $self NoteSpent
        }
        dict keys [dict filter $Unpub script {id left} { expr {$p in $left} }]
    }

    # An archived OMEMO message was read, and one that spent a pre-key: the
    # bundle goes up again once the query, or the walk, is over.
    method archived {} { set mamHadOmemo 1 }
    method republishLater {} { set PostponedRepublish 1 }

    # The connection is gone. The heals and beats held, and the deadlines,
    # live on.
    method down {} {
        set mamHadOmemo 0
        set PostponedRepublish 0
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_spent { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
