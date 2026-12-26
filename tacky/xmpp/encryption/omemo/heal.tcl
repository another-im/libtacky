if 0 {
    tacky_omemo_heal - broken sessions healed, and heartbeats: the OMEMO
    module's part `heal`.

    A message that does not decrypt has us send the device an empty message
    with a new key exchange (Heal), at most once a device and HEAL_WINDOW_MS,
    and a run of them that nobody answers ends (HEAL_RESENDS). A session
    that only one side writes under gets an empty message now and then
    (Heartbeat). In an archive walk both wait for its end (spent.tcl).

    The checks it keeps: only a device its owner's list names, and that the
    user did not refuse, is healed (HealIfListed, Rekey): the ones asked for
    are kept across connections, so that a server cannot make us send more
    by dropping the stream.
}

tacky::type tacky_omemo_heal {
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

    # {jid device profile} -> the earliest clock-ms a heal may run again, kept
    # across reconnects (HEAL_WINDOW_MS).
    variable HealAt {}
    # {jid device profile} -> heals in a row that only sent an unanswered
    # re-key's key exchange again (HEAL_RESENDS); forgotten once a message
    # from the device reads (Unwrap). Kept across reconnects with HealAt.
    variable HealResends {}

    # Rebuild a broken session: fetch the device's bundle afresh (the one that
    # made the broken session is no evidence) and send the empty message of a
    # session built from it, which the peer adopts. At most once per device
    # and profile in HEAL_WINDOW_MS, so two confused clients cannot re-key in
    # a loop; $force (reset_sessions) goes past the window. Only a listed
    # device is healed, its list read first when unknown: the sid is the
    # sender's to choose, and each heal costs a fetch and a deadline.
    # Deadlines passed, or further ahead than a window (a clock set back), are
    # forgotten; past HEAL_MAX of them no heal runs.
    method Heal {jid dev p {force 0}} {
        if {$p ni $::xmpp::client::omemo::PROFILES} return
        set listKey [list $jid $p]
        if {![$omemo ListKnown {*}$listKey]} {
            $omemo FetchDevicelist $jid $p [mymethod HealIfListed $dev $force]
            return
        }
        if {$dev ni [$omemo ListOf {*}$listKey]} {
            jlog debug "OMEMO heal $jid/$dev ($p): not on the $p device list, not healed"
            return
        }
        set key [list $jid $dev $p]
        set now [tacky::clock milliseconds]
        set window $::xmpp::client::omemo::HEAL_WINDOW_MS
        set HealAt [dict filter $HealAt script {k at} {
            expr {$at > $now && $at - $now <= $window}
        }]
        if {!$force && [dict exists $HealAt $key]} {
            jlog debug "OMEMO heal $jid/$dev: inside the window, skipped"
            return
        }
        if {!$force && [dict size [dict filter $HealAt script {k at} {
                expr {[lindex $k 0] eq $jid}}]] >= $::xmpp::client::omemo::HEAL_JID_MAX} {
            jlog debug "OMEMO heal $jid/$dev ($p): $::xmpp::client::omemo::HEAL_JID_MAX devices of $jid\
                healed inside the window, skipped"
            return
        }
        if {![dict exists $HealAt $key] && [dict size $HealAt] >= $::xmpp::client::omemo::HEAL_MAX} {
            jlog warn "OMEMO heal $jid/$dev ($p): [dict size $HealAt] heals inside the window, skipped"
            return
        }
        dict set HealAt $key [expr {$now + $window}]
        # A session our last heal restarted and the peer has not answered
        # yet: another restart would let go of the state before it, which
        # the peer may still be sending under (Rekey). The key exchange
        # goes again on the current state instead, nothing fetched -- for
        # HEAL_RESENDS heals in a row with nothing read from the device;
        # the next one starts over from a fresh bundle, as does the user's
        # reset.
        if {!$force && [$omemo IdentityLoaded]} {
            set sess [$omemo Session $jid $dev $p]
            set resends [dict getdef $HealResends $key 0]
            if {$sess ne "" && [tacky::omemo::ratchet session restart_pending $sess]
                    && $resends < $::xmpp::client::omemo::HEAL_RESENDS} {
                if {[$omemo trustOf $jid $dev] in {untrusted compromised}} {
                    jlog debug "OMEMO heal $jid/$dev ($p): untrusted, not healed"
                    return
                }
                dict set HealResends $key [incr resends]
                $self SendEmpty $jid $p [$omemo EmptyMessage $jid $dev $p]
                jlog debug "OMEMO heal $jid/$dev ($p): the last re-key is unanswered, its key exchange sent again ($resends)"
                return
            }
        }
        dict unset HealResends $key
        jlog debug "OMEMO heal $jid/$dev ($p): fetching bundle[expr {$force ? " (reset)" : ""}]"
        $omemo FetchBundle $jid $dev $p [mymethod AfterHealBundle]
    }

    # The list a heal waited for: it goes ahead when the list names the
    # device.
    method HealIfListed {dev force jid p devices known {final 1}} {
        if {!$known || $dev ni $devices} {
            jlog debug "OMEMO heal $jid/$dev ($p): not on the $p device list, not healed"
            return
        }
        $self Heal $jid $dev $p $force
    }

    method AfterHealBundle {jid dev p ok} {
        if {!$ok || ![$omemo IdentityLoaded]} {
            jlog debug "OMEMO heal $jid/$dev: no usable bundle"
            return
        }
        # A bundle the ratchet refuses raises; logged here, the old session
        # left in place.
        if {[catch {$omemo Rekey $jid $dev $p} h]} {
            jlog warn "OMEMO heal $jid/$dev ($p): the bundle did not build a session: $h"
            return
        }
        if {[dict get $h status] ne "ok"} {
            jlog debug "OMEMO heal $jid/$dev: [dict get $h status]"
            return
        }
        $self SendEmpty $jid $p [dict get $h enc]
        jlog debug "OMEMO heal $jid/$dev ($p): re-keyed, key transport sent"
        $omemo ResolvedBundleFetch $jid
    }

    # An empty OMEMO message over the session there is, nothing fetched or
    # rebuilt: the reply a sending chain's forward secrecy waits for
    # (XEP-0384: after 53 messages with none sent back), or the answer a key
    # exchange repeats itself until it has.
    # $answer: the message answers a key exchange, and is stored for the
    # sender's archive; a heartbeat alone is not (SendEmpty).
    method Heartbeat {jid dev p {answer 0}} {
        if {![$omemo IdentityLoaded] || $p ni $::xmpp::client::omemo::PROFILES} return
        if {[$omemo Session $jid $dev $p] eq ""} {
            jlog debug "OMEMO heartbeat $jid/$dev ($p): no session"
            return
        }
        $self SendEmpty $jid $p [$omemo EmptyMessage $jid $dev $p] $answer
        jlog debug "OMEMO [expr {$answer ? "answer" : "heartbeat"}] $jid/$dev ($p): sent"
    }

    # The message around a payload-less <encrypted/>: no body, since there
    # is nothing for a client without OMEMO to show; under :2 an EME hint
    # names it, under 0.3 none, as 0.3 clients write it. A store hint when
    # $stored, so it reaches a device that is offline through its archive:
    # a heal's re-key and the answer to a key exchange, which the sender
    # repeats on every message until it reads one. A 0.3 heartbeat carries
    # one too, as OMEMO 0.3 asks ("SHOULD include a <store/> hint"), so an
    # offline peer device takes its ratchet step from it. An OMEMO 2
    # heartbeat alone (XEP-0384
    # 6: so the sender takes a ratchet step) is not stored: OMEMO 2 asks
    # nothing of the kind, a device offline takes the same step from our
    # next message, and every stored heartbeat is a row each of our devices
    # reads again at every catch-up.
    method SendEmpty {jid p enc {stored 1}} {
        if {$p eq "legacy"} { set stored 1 }
        $client write [j message -to $jid -type chat {
            j #as-is [encToNode $enc]
            if {$p eq "v2"} {
                j encryption -ns $::xmpp::client::omemo::NS_EME -namespace [ns v2]
            }
            if {$stored} { j store -ns $::xmpp::client::omemo::NS_HINTS }
        }]
    }

    # reset_sessions -jid J: every device of the peer known this connection
    # gets a fresh bundle and a key transport, a heal past the heal window;
    # trust is untouched. How many; refused while no device is known.
    method reset_sessions {args} {
        set peerJid [dict get $args -jid]
        if {![$omemo IdentityLoaded]} {
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        set n 0
        foreach p $::xmpp::client::omemo::PROFILES {
            foreach dev [$omemo ListOf $peerJid $p] {
                $self Heal $peerJid $dev $p 1
                incr n
            }
        }
        if {$n == 0} {
            return -code error -errorcode {OMEMO NO_DEVICES} \
                "no OMEMO device of $peerJid is known yet"
        }
        return $n
    }
    # A message from the device read: a heal's run of resends starts over;
    # and all of it forgotten with the device.
    method HealsAnswered {jid dev p} { dict unset HealResends [list $jid $dev $p] }
    method HealForgotten {jid dev p} {
        dict unset HealAt [list $jid $dev $p]
        dict unset HealResends [list $jid $dev $p]
    }
}
# The module's procs by their bare names, as its methods call them.
namespace eval ::tacky_omemo_heal { namespace path [list ::xmpp::client::omemo ::tacky_omemo {*}[namespace path]] }
