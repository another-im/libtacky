if 0 {
    tacky_message_tickwait - a sealed receipt or marker of ours that need not
    be sent: the message module's part `tickwait`.

    Each device of the account answers a message that reached it, and each
    sealed answer is a stanza the archive keeps for everyone (markers.tcl
    SendMarker). So in a chat whose signals go sealed (sealedsignals
    sealable) a receipt waits a moment, and is not sent when
      another device of ours has said it meanwhile (the sent carbon of its
      receipt, or the archive's copy), or
      a <displayed/> of ours, this device's or another's, says it and more,
      to a contact whose devices all read it so (PeerCovers).
    A <displayed/> goes at once; more of the same chat within GapMs of it
    wait for the gap's end, and the newest goes.

    A device in use answers first (WaitActive, ms), one that is not after it
    (WaitIdle), so that a phone lying about hears that it need not. One with
    nobody to wait for sends at once. The peer sees nothing later than
    WaitIdle's end.

    Nothing of it is in the store: what waits as the account closes, the
    link is suspended or the stream goes to the call tier is sent then
    (flush). While the link is down it stays, and waits once more on the
    next stream, which first brings what the others said.

    The face:
      receipt CHAT TO NSS ID FIX   a receipt of ID to the device TO; FIX 1,
                                   ID is a correction
      displayed CHAT ID AT         a marker for the message ID, the row at AT
      heard CHAT STANZA            a copy of what another device of ours sent
      said CHAT TIER ID            the same, read already: read or delivered
      up                           a stream, new or resumed
      flush                        everything that waits, now

    Of the module it asks SendMarker, IfMarkerParty, MarkersEnabled, IsLive
    and sealedsignals; of the client presence, active.
}

tacky::type tacky_message_tickwait {
    option -client -readonly yes
    option -message -readonly yes
    option -store -readonly yes

    variable client
    variable message
    variable store

    # number, rising as they came -> {chat to nss id fix due timer}: the
    # receipts that wait. `due` 1: its time is over, and the link or the
    # chat's gap is what it waits for.
    variable Waiting {}
    variable Seq 0
    # chat -> {shown id at timer}: a <displayed/> for the message `shown`
    # went less than GapMs ago; `id`, the row at `at`, is the one to go at the
    # gap's end, "" for none.
    variable Gaps {}

    typevariable WaitActive {200 700}
    typevariable WaitIdle {700 1800}
    # With no other device of ours online: long enough for a host to mark a
    # message it shows.
    typevariable WaitAlone {400 400}
    # Shorter than WaitIdle: a device lying about hears the marker that ends
    # the gap before it answers itself.
    typevariable GapMs 500
    typevariable MaxWaiting 256
    # What each libtacky since 1.4 says of itself, and no other client.
    typevariable OURS https://ns.another.im/hints/0

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
        $client bus subscribe $self <Closing> [mymethod flush]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        dict for {n w} $Waiting { tacky::clock after cancel [dict get $w timer] }
        dict for {chat g} $Gaps { tacky::clock after cancel [dict get $g timer] }
    }

    # -- receipts ------------------------------------------------------------

    method receipt {chatJid to nss id fix} {
        set w [dict create chat $chatJid to $to nss $nss id $id fix $fix due 0 timer ""]
        if {![$message sealedsignals sealable $chatJid]} {
            $self SendReceipt $w
            return
        }
        set covers [expr {"urn:xmpp:chat-markers:0" in $nss && [$self PeerCovers $to]}]
        # A host may mark a message as it is told of it, before we are here.
        if {$covers && [dict exists $Gaps $chatJid] && [dict get $Gaps $chatJid shown] eq $id} return
        set active 1
        catch {set active [$client active]}
        if {[$self OthersOnline]} {
            set range [if {$active} {list {*}$WaitActive} else {list {*}$WaitIdle}]
        } elseif {$active && $covers} {
            set range $WaitAlone
        } else {
            # A phone asleep may be stopped before a timer runs, and no
            # other device answers for it.
            $self SendReceipt $w
            return
        }
        set n [incr Seq]
        dict set Waiting $n $w
        $self Arm $n $range
        if {[dict size $Waiting] > $MaxWaiting} { $self Send [lindex [dict keys $Waiting] 0] }
    }

    method Arm {n range} {
        lassign $range lo hi
        tacky::clock after cancel [dict get $Waiting $n timer]
        dict set Waiting $n due 0
        dict set Waiting $n timer [tacky::clock after \
            [expr {$lo + int(rand() * ($hi - $lo + 1))}] [mymethod Due $n]]
    }

    method Due {n} {
        if {![dict exists $Waiting $n]} return
        dict set Waiting $n due 1
        if {![$message IsLive]} return
        set chat [dict get $Waiting $n chat]
        # The marker at the gap's end says it.
        if {[dict exists $Gaps $chat] && $n in [$self CoveredBy $chat [dict get $Gaps $chat id]]} return
        $self Send $n
    }

    method Send {n} {
        set w [dict get $Waiting $n]
        $self Drop $n
        # The user may have turned them off, or the contact away, since.
        if {![$message MarkersEnabled]} return
        $message IfMarkerParty [dict get $w chat] [mymethod SendReceipt $w]
    }

    method SendReceipt {w} {
        $message SendMarker [dict get $w to] received [dict get $w nss] [dict get $w id] [dict get $w chat]
    }

    method Drop {n} {
        tacky::clock after cancel [dict get $Waiting $n timer]
        dict unset Waiting $n
    }

    # The receipts a <displayed/> naming $id makes needless: that message's,
    # and those of the messages the same device of the contact sent before it.
    # Another device's may stand elsewhere in the contact's own order; and a
    # marker that names a correction covers up to the line corrected, which
    # may stand above them all.
    method CoveredBy {chatJid id} {
        if {$id eq ""} { return {} }
        set at ""
        dict for {n w} $Waiting {
            if {[dict get $w chat] eq $chatJid && [dict get $w id] eq $id} { set at $n }
        }
        if {$at eq ""} { return {} }
        set named [dict get $Waiting $at]
        if {![$self PeerCovers [dict get $named to]]} { return {} }
        set out {}
        dict for {n w} $Waiting {
            if {[dict get $w chat] ne $chatJid || [dict get $w to] ne [dict get $named to]
                    || "urn:xmpp:chat-markers:0" ni [dict get $w nss]} continue
            if {$n == $at || ($n < $at && ![dict get $named fix])} { lappend out $n }
        }
        return $out
    }

    # Whether the contact's devices take a <displayed/> for the receipt of the
    # message it names and of those before it, as each libtacky does
    # (messagestore markRemoteStatus): the device the message came from
    # ($to) and every other one online say that they are ours. Kaidan shows a
    # message as delivered on its receipt alone, and Conversations stops at the
    # first earlier one that had none. A device whose capabilities are not
    # known yet is not one of ours.
    method PeerCovers {to} {
        if {[catch {$client presence resources -jid [jid bare $to]} online]} { return 0 }
        if {![dict exists $online [jid resource $to]]} { return 0 }
        dict for {- entry} $online {
            if {$OURS ni [dict getdef [dict getdef $entry client {}] features {}]} { return 0 }
        }
        return 1
    }

    method OthersOnline {} {
        set mine [$client cget -jid]
        if {[catch {$client presence resources -jid [jid bare $mine]} online]} { return 0 }
        expr {[dict size [dict remove $online [jid resource $mine] ""]] > 0}
    }

    # -- markers -------------------------------------------------------------

    method displayed {chatJid id at} {
        if {![$message sealedsignals sealable $chatJid]} {
            $self SendDisplayed $chatJid $id
            return
        }
        if {[dict exists $Gaps $chatJid]} {
            set g [dict get $Gaps $chatJid]
            if {$id ne [dict get $g shown] && $at > [dict get $g at]} {
                dict set Gaps $chatJid id $id
                dict set Gaps $chatJid at $at
            }
            return
        }
        $self Show $chatJid $id $at
    }

    method Show {chatJid id at} {
        dict set Gaps $chatJid [dict create shown $id id "" at $at \
            timer [tacky::clock after $GapMs [mymethod GapOver $chatJid]]]
        foreach n [$self CoveredBy $chatJid $id] { $self Drop $n }
        $self SendDisplayed $chatJid $id
    }

    method SendDisplayed {chatJid id} {
        $message SendMarker $chatJid displayed urn:xmpp:chat-markers:0 $id $chatJid
    }

    method GapOver {chatJid} {
        if {![dict exists $Gaps $chatJid]} return
        set g [dict get $Gaps $chatJid]
        tacky::clock after cancel [dict get $g timer]
        dict unset Gaps $chatJid
        if {[dict get $g id] ne "" && [$message MarkersEnabled]} {
            $message IfMarkerParty $chatJid \
                [mymethod Show $chatJid [dict get $g id] [dict get $g at]]
        }
        # What waited for that marker and is not said by it.
        if {![$message IsLive]} return
        foreach n [dict keys $Waiting] {
            if {[dict get $Waiting $n chat] eq $chatJid && [dict get $Waiting $n due]} { $self Send $n }
        }
    }

    # -- our other devices ---------------------------------------------------

    method heard {chatJid stanza} {
        set id [xsearch $stanza displayed -ns urn:xmpp:chat-markers:0 -get @id]
        if {$id ne ""} {
            $self said $chatJid read $id
            return
        }
        foreach ns {urn:xmpp:receipts urn:xmpp:chat-markers:0} {
            $self said $chatJid delivered [xsearch $stanza received -ns $ns -get @id]
        }
    }

    method said {chatJid tier id} {
        if {$id eq ""} return
        if {$tier ne "read"} {
            dict for {n w} $Waiting {
                if {[dict get $w chat] eq $chatJid && [dict get $w id] eq $id} { $self Drop $n }
            }
            return
        }
        foreach n [$self CoveredBy $chatJid $id] { $self Drop $n }
        if {![dict exists $Gaps $chatJid] || [dict get $Gaps $chatJid id] eq ""} return
        set ts [$store ownMarkerTs $chatJid $id]
        if {$ts ne "" && $ts >= [dict get $Gaps $chatJid at]} { dict set Gaps $chatJid id "" }
    }

    # -- the link ------------------------------------------------------------

    method up {} {
        foreach n [dict keys $Waiting] { $self Arm $n $WaitIdle }
    }

    method flush {args} {
        foreach chat [dict keys $Gaps] { $self GapOver $chat }
        foreach n [dict keys $Waiting] {
            if {[dict exists $Waiting $n]} { $self Send $n }
        }
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_tickwait { namespace path [list ::tacky_message {*}[namespace path]] }
