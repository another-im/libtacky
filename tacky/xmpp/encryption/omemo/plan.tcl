if 0 {
    tacky_omemo_plan - whom a message goes to, and under which profile: the
    OMEMO module's part `plan`.

    A plan is every device of the peers and of our own but this one, each
    with its session, under the best profile it is listed under (Plan). It
    is not ready while a list or a key is missing, and says which. A device
    that cannot be used is left out, with the reason: it waits for the
    user's word, it is refused, it is on 0.3 alone in a chat under OMEMO 2.
    PlanWith is a chat's, with the errors a send answers.

    The checks it keeps: a device that has shown it speaks OMEMO 2 is never
    written to under 0.3 because its list or bundle is withheld
    (Downgraded); 0.3 is taken only for a device whose OMEMO 2 bundle could
    not be had and that never proved it; no device is used but by Usable's
    word; a send that reaches nobody is an error, never sent in the clear.
}

tacky::type tacky_omemo_plan {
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

    # The OMEMO 0.3 sessions started whose device has not written a message
    # to us since, by our send's plan or its key exchange: {jid device} -> 1
    # (LegacyStarted), kept across reconnects (a reply may come on the next
    # connection) while the client lives, until the device is told or
    # forgotten (ForgetDevice). And who was told of one: {chat jid} -> the
    # device the notice named, one notice per chat and sender per
    # connection, emptied on <Disconnect> (and so on a <Ready> that is no
    # resume).
    variable LegacyPending {}
    variable LegacyTold {}

    # Whom a message to $jids goes to, and under which profile: every usable
    # device (listed, and trusted, or undecided under blind trust: Usable) of
    # $jids and of this account, under $ps, the profiles the chat's mode
    # allows, best first. Each device gets the best profile it is listed
    # under, and this device the best any other got. Never partial: a usable
    # device with no session and no bundle yet holds the whole message, since
    # one left out could never read it; one whose bundle could not be had this
    # connection is left out, and not written under another profile instead.
    # Under a mode that allows :2, a device proven to speak it whose :2 list
    # no longer names it is not written in 0.3 (Downgraded). Returns {status S
    # ...}:
    #   ok             targets {{jid device profile session} ...}, left
    #                  {{jid device why} ...}: why `downgrade`,
    #                  `legacy_only` for a device on a 0.3 list alone under
    #                  modern, or its trust for one not Usable: `undecided`
    #                  (blind trust off, or a device of the peer verified),
    #                  `untrusted` or `compromised`
    #   not_ready      missing_device_lists {{jid profile} ...},
    #                  missing_bundles {{jid device profile} ...}: fetch
    #                  them and try again
    #   no_recipients  unreached {jid ...}, left: peers none of whose
    #                  devices can be reached; every peer is reached or
    #                  nothing is sent, and our devices alone make no send
    # With $only the plan is for that one device of the one JID in $jids, and
    # no other, ours or theirs, is looked at or waited for (PlanDevice).
    method Plan {jids ps {room ""} {only ""}} {
        set accountJid [$omemo AccountJid]
        set Device [$omemo DeviceId]
        set peers [lsearch -all -inline -not -exact $jids $accountJid]
        set targets {}
        set left {}
        set missingLists {}
        set missingBundles {}
        set blind [$omemo blind_trust]
        if {$only eq ""} { set jids [linsert $peers end $accountJid] }
        foreach jid $jids {
            set known 1
            foreach p $ps {
                if {![$omemo ListKnown $jid $p]} {
                    lappend missingLists [list $jid $p]
                    set known 0
                }
            }
            if {!$known} continue
            set verified [$omemo AnyVerified $jid]
            set guest [expr {$room ne "" && [$omemo IsGuestIn $room $jid $verified]}]
            # Its lists, read once for all its devices.
            set on {}
            set devs {}
            foreach p $ps {
                dict set on $p [$omemo ListOf $jid $p]
                foreach dev [dict get $on $p] {
                    if {$dev ni $devs && ($only eq "" || $dev == $only)} { lappend devs $dev }
                }
            }
            if {"legacy" ni $ps} {
                # Modern: what a 0.3 list alone names is not reached.
                foreach dev [$omemo ListOf $jid legacy] {
                    if {$dev ni $devs && !($jid eq $accountJid && $dev == $Device)} {
                        lappend left [list $jid $dev legacy_only]
                    }
                }
            }
            # Our own devices take a profile the peers' devices are written
            # in when they are listed under it (the peers come first): one
            # element for everyone, rather than a second one, the payload
            # sealed again, that only our own devices read -- a message to
            # a peer on 0.3 alone from an account with another device on
            # a peer on 0.3 alone from an account with another device on both
            # lists would go out twice over. A device of ours listed
            # under :2 alone is still written in :2.
            set order $ps
            if {$jid eq $accountJid} {
                set used [lsort -unique [lmap t $targets { lindex $t 2 }]]
                set order [concat [lmap q $ps { if {$q ni $used} continue; set q }] \
                    [lmap q $ps { if {$q in $used} continue; set q }]]
            }
            set unheard [$omemo UnheardOf $jid $devs $verified $room $blind $guest]
            foreach dev $devs {
                if {$jid eq $accountJid && $dev == $Device} continue
                set p [$self ProfileFor $jid $dev $on $order]
                if {$p eq "legacy" && "v2" in $ps && [$self Downgraded $jid $dev]} {
                    lappend left [list $jid $dev downgrade]
                    continue
                }
                if {![$omemo Usable $jid $dev $verified $blind $room $guest]} {
                    # Kept in `left` with its trust, so a send that reaches
                    # no one says why (PlanWith): a key awaiting the user's
                    # decision is theirs to settle.
                    set t [$omemo trustOf $jid $dev]
                    lappend left [list $jid $dev [expr {$t in {untrusted compromised} ? $t : "undecided"}]]
                    continue
                }
                if {$jid eq $accountJid && [$omemo OwnKexSilent $dev $p]} continue
                if {$dev in $unheard} continue
                set sess [$omemo Session $jid $dev $p]
                set slot [list $jid $dev $p]
                if {$sess eq ""} {
                    if {[$omemo BundleFailed $jid $dev $p]} continue
                    if {[$omemo BundleOf $jid $dev $p] eq ""
                            || [$omemo BundleStale $slot]} {
                        lappend missingBundles $slot
                        continue
                    }
                    $omemo BundleUsed $jid $dev $p 1
                    if {[catch {$omemo StartSession $jid $dev [$omemo BundleOf $jid $dev $p]} sess]} {
                        # It would not on a retry either: left out rather than
                        # hold every message to the peer.
                        jlog warn "OMEMO $jid/$dev ($p): no session from its bundle: $sess"
                        $omemo BundleFailed $jid $dev $p 1
                        $omemo Changed
                        continue
                    }
                    # Told when the device writes to us (LegacyStarted).
                    if {$p eq "legacy" && $jid ne $accountJid} {
                        dict set LegacyPending [list $jid $dev] 1
                    }
                }
                lappend targets [list $jid $dev $p $sess]
            }
        }
        if {[llength $missingLists] || [llength $missingBundles]} {
            return [dict create status not_ready missing_device_lists $missingLists \
                missing_bundles $missingBundles]
        }
        if {$only ne "" && ![llength $targets]} {
            return [dict create status no_recipients unreached $jids left $left]
        }
        # This device is a recipient only when no one else is (a note to
        # oneself from an account with no other device), under the best
        # profile allowed: nothing reads our own messages back (our own sid
        # is an echo), and a key to ourselves would ride in every message as a
        # key exchange for good, the self-session never answering it.
        if {![llength $targets]} {
            set p0 [lindex $ps 0]
            lappend targets [list $accountJid $Device $p0 [$omemo SelfSession $p0]]
        }
        foreach l $left {
            lassign $l jid dev why
            # A device left out for its trust is the user's choice, told by
            # the send that reaches no one (PlanWith), not by every send.
            if {$why ni {downgrade legacy_only}} continue
            jlog inform "OMEMO $jid/$dev left out of the send: [expr {$why eq "downgrade"
                ? "it speaks OMEMO 2 and its :2 list no longer names it"
                : "it speaks OMEMO 0.3 alone and the chat is OMEMO 2 only"}]"
        }
        set reached [lsort -unique [lmap t $targets { lindex $t 0 }]]
        set unreached [lmap jid $peers { if {$jid in $reached} continue; set jid }]
        if {[llength $unreached]} {
            return [dict create status no_recipients unreached $unreached left $left]
        }
        return [dict create status ok targets $targets left $left]
    }

    # $jid's device $dev wrote its first message to $chat in an OMEMO 0.3
    # session started since the client did, on this connection or an
    # earlier one (LegacyPending: by our send's plan from its bundle, or by
    # its key exchange): told to $chat as a notice
    # (omemo:<LegacySession>, message.tcl) under mode auto, so the user sees
    # a device writing 0.3 where :2 was possible. Only a device a message
    # came from, and once per chat and sender per connection (LegacyTold);
    # a session our send
    # starts is told when its device writes, not when it starts. Not under a
    # mode the user chose, not for our own devices, not for what is no
    # message (a key transport, a call's seal: DoDecrypt's $noticeChat "").
    method LegacyStarted {jid dev chat} {
        set accountJid [$omemo AccountJid]
        dict unset LegacyPending [list $jid $dev]
        if {$chat eq "" || $jid eq $accountJid} return
        if {[$omemo ModeOf $chat] ne "auto"} return
        set told [list $chat $jid]
        if {[dict exists $LegacyTold $told]} {
            jlog debug "OMEMO 0.3 session with $jid/$dev in $chat: not told,\
                device [dict get $LegacyTold $told] was this connection"
            return
        }
        dict set LegacyTold $told $dev
        $client bus publish omemo:<LegacySession> -chat $chat -jid $jid \
            -device $dev -direction in
    }

    # Whether a device of $jid proven to speak :2 cannot be written in it now:
    # its :2 list no longer names it, or names it with no bundle to be had and
    # no session. Plan does not write it in 0.3 instead: a server withholding
    # :2 keys is the attack that would choose the downgrade.
    method Downgraded {jid dev} {
        if {"v2" ni [dict getdef [$omemo Row $jid $dev] proven {}]} { return 0 }
        set key [list $jid v2]
        if {![$omemo ListKnown {*}$key]} { return 0 }
        if {$dev ni [$omemo ListOf {*}$key]} { return 1 }
        return [expr {[$omemo BundleFailed $jid $dev v2]
            && [$omemo Session $jid $dev v2] eq ""}]
    }

    # The plan for $chatJid's devices and ours under $ps, or raise as
    # encrypt_message does. A list still to come is fetched and holds the
    # send; so are missing bundles, ahead of the queue. A peer reached by no
    # device is asked for its bundles once more before the send fails
    # (RefetchForSend).
    method PlanWith {chatJid ps} {
        set accountJid [$omemo AccountJid]
        if {![$omemo IdentityLoaded]} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "OMEMO account not initialised yet"
        }
        set chatJid [jid bare $chatJid]
        $omemo RequireOwnListed
        # Our own lists and the plan take every profile allowed, so our
        # devices are reached whichever the peer's speak.
        $omemo RequirePeerDevices $chatJid $ps
        foreach p $ps {
            if {![$omemo ListKnown $accountJid $p]} {
                $omemo FetchDevicelist $accountJid $p
                return -code error -errorcode TACKY_OMEMO_NOT_READY "own $p device list not fetched yet"
            }
        }
        set r [$self Plan [list $chatJid] $ps]
        switch -- [dict get $r status] {
            ok {
                jlog debug "OMEMO encrypt -> $chatJid: [llength [dict get $r targets]] device(s)\
                    ([join [lmap t [dict get $r targets] { lindex $t 2 }] { }])"
                return $r
            }
            not_ready {
                $self FetchMissing $r 1
                jlog debug "OMEMO encrypt -> $chatJid: not ready\
                    ([llength [dict get $r missing_bundles]] bundle(s),\
                     [llength [dict get $r missing_device_lists]] list(s) to fetch)"
                return -code error -errorcode TACKY_OMEMO_NOT_READY "fetching keys for $chatJid"
            }
        }
        # A device may only not have published its bundle when we asked.
        if {[$omemo RefetchForSend $chatJid $ps]} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "fetching keys for $chatJid again"
        }
        if {[llength [lsearch -all -index 2 -exact [dict get $r left] downgrade]]} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL DOWNGRADE} \
                "no usable recipients for $chatJid: its OMEMO 2 keys are withheld"
        }
        # Every device of the peer left out for its trust: say which, so the
        # user can settle it (a key awaiting a decision first: that one is
        # theirs to make, where a distrusted one was made).
        set peerLeft [lsearch -all -inline -exact -index 0 [dict get $r left] $chatJid]
        set undecided [lsearch -all -inline -exact -index 2 $peerLeft undecided]
        if {[llength $undecided]} {
            set n [llength $undecided]
            return -code error -errorcode {TACKY_OMEMO_TERMINAL UNDECIDED} \
                "no usable recipients for $chatJid: [expr {$n == 1 ? "its device's key awaits" : "$n of its devices' keys await"}]\
                 a trust decision[expr {[$omemo blind_trust] ? "" : " (blind trust is off)"}]"
        }
        if {[llength $peerLeft] && [llength [lsearch -all -inline -not -regexp -index 2 $peerLeft {^(untrusted|compromised)$}]] == 0} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL UNTRUSTED} \
                "no usable recipients for $chatJid: none of its devices is trusted"
        }
        return -code error -errorcode TACKY_OMEMO_TERMINAL "no usable recipients for $chatJid"
    }

    # The plan for device $dev of $jid alone, under $ps: what goes to one
    # device and is read by no other (a call's seal, to the device that is in
    # the call). Its list and its key are all that is waited for, and the key
    # is asked for past the queue; by the same checks as any send otherwise.
    # Raises TACKY_OMEMO_NOT_READY as PlanWith does, {TACKY_OMEMO_TERMINAL
    # DEVICE} when the device cannot be written to: not listed, no key to be
    # had, or not by its trust (trustOf says which).
    method PlanDevice {jid dev ps} {
        if {![$omemo IdentityLoaded]} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "OMEMO account not initialised yet"
        }
        set jid [jid bare $jid]
        $omemo RequireOwnListed
        $omemo RequirePeerDevices $jid $ps
        set r [$self Plan [list $jid] $ps "" $dev]
        switch -- [dict get $r status] {
            ok { return $r }
            not_ready {
                $self FetchMissing $r now
                return -code error -errorcode TACKY_OMEMO_NOT_READY "fetching the key of $jid/$dev"
            }
        }
        if {[$omemo RefetchForCall $jid $dev $ps]} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "fetching the key of $jid/$dev again"
        }
        return -code error -errorcode {TACKY_OMEMO_TERMINAL DEVICE} "$jid/$dev cannot be encrypted to"
    }

    # Fetch what a plan said is missing; bundles by $urgent (FetchBundle).
    method FetchMissing {r urgent} {
        foreach entry [dict get $r missing_device_lists] {
            lassign $entry jid p
            $omemo FetchDevicelist $jid $p
        }
        foreach entry [dict get $r missing_bundles] {
            lassign $entry jid dev p
            $omemo FetchBundle $jid $dev $p {} $urgent
        }
    }

    # The profile Plan would write $jid's device $dev in under $ps, "" when it
    # would not write to it (Plan's rule, reading only).
    method DeviceProfile {jid dev ps} {
        set on {}
        foreach q $ps { dict set on $q [$omemo ListOf $jid $q] }
        set p [$self ProfileFor $jid $dev $on $ps]
        if {$p eq "legacy" && "v2" in $ps && [$self Downgraded $jid $dev]} { return "" }
        if {$p ne "" && [$omemo BundleFailed $jid $dev $p]
                && [$omemo Session $jid $dev $p] eq ""} { return "" }
        return $p
    }

    # The profile $dev is written under, of those in $order: the first it is
    # listed under (ON, profile -> list) with a session or a bundle that did
    # not fail this connection; none such, the first it is listed under,
    # which a send then skips; "" for one on no list. So a device of our own
    # on both lists is written in :2 when the 0.3 slot the peers take timed
    # out, rather than left out. A peer's goes past :2 to 0.3 whatever has
    # become of its 0.3 bundle, so that a downgrade is seen (Downgraded).
    method ProfileFor {jid dev on order} {
        set own [expr {$jid eq [$omemo AccountJid]}]
        set first ""
        foreach q $order {
            if {$dev ni [dict get $on $q]} continue
            if {$first eq ""} { set first $q }
            if {($q ne "v2" && !$own) || [$omemo Session $jid $dev $q] ne ""
                    || ![$omemo BundleFailed $jid $dev $q]} { return $q }
        }
        return $first
    }
    # Whether a 0.3 session with the device was made and it has not written
    # under it yet (LegacyStarted); $on 1 says it was.
    method LegacyIsNew {jid dev {on 0}} {
        if {$on} { dict set LegacyPending [list $jid $dev] 1 }
        dict exists $LegacyPending [list $jid $dev]
    }
    method forgot {jid dev} { dict unset LegacyPending [list $jid $dev] }

    # The connection is gone: who was told of a 0.3 session is told again.
    method down {} { set LegacyTold {} }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_plan { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
