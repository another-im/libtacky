# tacky_pep_expiry - https://ns.another.im/pep-expiry/0, a status that ends by itself.
#
# libtacky's own extension to the personal-eventing statuses (mood.tcl,
# activity.tcl): an optional
#
#     <expires xmlns='https://ns.another.im/pep-expiry/0' at='2026-10-21T18:00:00Z'/>
#
# inside the <mood/> or <activity/> payload, `at` a XEP-0082 DateTime. Other
# clients ignore the element (both XEPs let a payload carry a child of
# another namespace) and see a normal status until the next publish. Our
# readers take a status past its `at` as none: one that arrives expired is
# no status, and one kept in the store reads as none once its time is past;
# a timer per publisher says <Changed> at that moment (the module's
# -onexpire). The publishing device also takes it off the server: at the
# expiry when it is online, else at its next sign-in, it reads its own node
# and publishes the empty payload only when the item there is still the one
# it published (same `at`), so a status another device published since is
# never cleared.
#
# One instance per module, built by it:
#
#   tacky_pep_expiry NAME -client C -ns NODE -name MOD -onexpire CMD
#           -parse CMD -clearitem CMD
#       -onexpire  {*}CMD JID US   the status JID published expiring at US
#                                  is due: the module forgets it if it is
#                                  still the one kept
#       -parse     {*}CMD ITEM     -> the expiry (us) the payload of a
#                                  fetched <item/> carries, 0 for none
#       -clearitem {*}CMD          -> the <item/> that clears the node
#   $e watch JID US        a timer for JID's status expiring at US (0: none);
#                          replaces JID's earlier one
#   $e published US        we published a status expiring at US (0: one
#                          without expiry): the server copy to clear, kept
#                          in the account's setting MOD_expiry_pending
#
# The procs pep_expiry_node US (the element), pep_expiry_parse PAYLOAD (its
# `at` in microseconds, 0 for none or an unreadable one), pep_expiry_check
# WHAT US (a `set`'s -expires checked) and pep_own_child CHILD NS are shared.

namespace eval ::tacky_pep_expiry_ns {
    variable NS https://ns.another.im/pep-expiry/0
}

# The <expires/> element for an expiry in microseconds since the epoch.
proc pep_expiry_node {us} {
    j expires -ns $::tacky_pep_expiry_ns::NS -at [FormatTimestampISO $us]
}

# The expiry a payload carries: microseconds, 0 when it has none or its `at`
# is no XEP-0082 DateTime.
proc pep_expiry_parse {payload} {
    foreach child [dict getdef $payload children {}] {
        if {[dict get $child tag] ne "expires"
                || [dict getdef $child ns ""] ne $::tacky_pep_expiry_ns::NS} continue
        set at [dict getdef [dict getdef $child attrs {}] at ""]
        set us [ParseTimestamp [string trim $at]]
        if {$us eq "" || $us <= 0} { return 0 }
        return $us
    }
    return 0
}

# An -expires argument of WHAT's `set`: microseconds since the epoch in the
# future, or 0 (or "") for none; kept to the millisecond. Errors otherwise.
proc pep_expiry_check {what us} {
    if {$us eq ""} { return 0 }
    if {![string is entier -strict $us] || $us < 0} {
        error "$what set: -expires must be microseconds since the epoch, or 0"
    }
    if {$us == 0} { return 0 }
    if {$us <= [tacky::clock microseconds]} {
        error "$what set: -expires is in the past"
    }
    # XEP-0082's DateTime has four digits of year: a later stamp is written
    # as one the reader takes for none (interop issue 1, M25).
    if {$us > 253402300799999999} {
        error "$what set: -expires is past the year 9999"
    }
    return [expr {$us / 1000 * 1000}]
}

# Whether a child of a PEP payload is in the payload's own namespace: the
# node dicts `j` builds leave a child's ns empty, a parsed stanza names it.
proc pep_own_child {child ns} {
    expr {[dict getdef $child ns ""] in [list "" $ns]}
}

tacky::type tacky_pep_expiry {
    option -client -readonly yes
    option -ns -readonly yes
    option -name -readonly yes
    option -onexpire -default ""
    option -parse -default ""
    option -clearitem -default ""

    # The longest a timer waits before it looks again: `after` takes an
    # int's worth of milliseconds.
    typevariable MaxDelayMs 86400000

    variable client
    # jid -> {afterId us}
    variable Timers -array {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client bus subscribe $self pubsub:<OwnInfo> [mymethod OnOwnInfo]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        foreach jid [array names Timers] {
            tacky::clock after cancel [lindex $Timers($jid) 0]
        }
    }

    method watch {jid us} {
        # Our item replaced by another expiring otherwise, or not at all
        # (another device's publish): what we published is no longer
        # there to clear (interop issue 1, M25: it stayed pending until
        # the next sign-in).
        if {$jid eq [$self Me]} {
            set pending [$self Pending]
            # One already past is the expiry itself, which Fire and
            # OnOwnInfo clear on the server.
            if {$pending > 0 && $us != $pending && [tacky::clock microseconds] < $pending} {
                $self published 0
            }
        }
        if {[info exists Timers($jid)]} {
            tacky::clock after cancel [lindex $Timers($jid) 0]
            unset Timers($jid)
        }
        if {$us eq "" || $us <= 0} return
        set delay [expr {max(0, ($us + 999) / 1000 - [tacky::clock milliseconds])}]
        if {$delay > $MaxDelayMs} { set delay $MaxDelayMs }
        set Timers($jid) [list [tacky::clock after $delay [mymethod Fire $jid $us]] $us]
    }

    method Fire {jid us} {
        unset -nocomplain Timers($jid)
        if {[tacky::clock microseconds] < $us} {
            # A long wait cut at MaxDelayMs, or a clock that ran slow.
            $self watch $jid $us
            return
        }
        if {$options(-onexpire) ne ""} {
            {*}$options(-onexpire) $jid $us
        }
        if {$jid eq [$self Me] && [$self Pending] == $us} {
            $self ClearOnServer
        }
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    method Key {} { return $options(-name)_expiry_pending }

    method Pending {} {
        set v ""
        catch {set v [$client setting get -key [$self Key]]}
        if {![string is entier -strict $v]} { return 0 }
        return $v
    }

    method published {us} {
        if {$us eq "" || $us <= 0} { set us "" }
        catch {$client setting set -key [$self Key] -value $us}
    }

    # A sign-in: an expiry of ours that passed while we were away is
    # cleared now; one still to come has its timer from the store (the
    # module's watch at load).
    method OnOwnInfo {args} {
        if {[dict getdef $args -pep unknown] eq "unsupported"} return
        set pending [$self Pending]
        if {$pending > 0 && [tacky::clock microseconds] >= $pending} {
            $self ClearOnServer
        }
    }

    # Read our node; clear it when its item is still ours, expiring as we
    # published it. With no stream it waits for the next sign-in.
    method ClearOnServer {} {
        if {[catch {$client conn state} st] || $st ne "connected"} return
        set pending [$self Pending]
        $client iq request -type get -to [$self Me] -payload [j pubsub \
            -ns http://jabber.org/protocol/pubsub [list j items -node $options(-ns) -max_items 1]] \
            -command [mymethod OnFetched $pending]
    }

    method OnFetched {pending stanza} {
        if {[$self Pending] != $pending} return
        if {[xsearch $stanza -get @type] eq "error"} {
            # No node (item-not-found) has nothing to clear; any other
            # refusal is tried again at the next sign-in.
            if {[dict get [stanza_error $stanza] condition] eq "item-not-found"} {
                $self published 0
            }
            return
        }
        set item [lindex [xsearch $stanza pubsub items item] end]
        set at 0
        if {$item ne "" && $options(-parse) ne ""} {
            set at [{*}$options(-parse) $item]
        }
        if {$at != $pending} {
            # Replaced or cleared already, here or by another device.
            $self published 0
            return
        }
        $client pubsub publishItem $options(-ns) [{*}$options(-clearitem)] {} \
            [mymethod OnCleared $pending]
    }

    method OnCleared {pending stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            jlog warn "$options(-name): the expired status was not cleared on the server: [dict get [stanza_error $stanza] condition]"
            return
        }
        if {[$self Pending] == $pending} { $self published 0 }
    }
}
