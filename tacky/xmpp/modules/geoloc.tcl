# tacky_geoloc - XEP-0080 User Location over PEP, shared with a whitelist.
#
# tacky geoloc publish -acc $acc -lat DEG -lon DEG ?-accuracy M? ?-text T?
#         ?-locality L? ?-country C? ?-timestamp US?
#     Publish where we are to the JIDs of the allowed list. -timestamp
#     (microseconds) defaults to now. Answers "" once the server has it.
# tacky geoloc stop -acc $acc
#     Publish an empty <geoloc/> (XEP-0080 §4: no location any more).
# tacky geoloc set_allowed -acc $acc -jids {bare ...}
#     Who may read our location: the node's whitelist (XEP-0060 member
#     affiliations). Kept in the account's settings and applied to the node
#     now when the stream is up (else at the next sign-in); answers "" once
#     the server has it.
# tacky geoloc allowed -acc $acc            -> {bare ...}
# tacky geoloc get -acc $acc -jid $bareJid  -> Location (active 0: none)
# tacky geoloc list -acc $acc               -> every Location kept, by JID
# tacky geoloc fetch -acc $acc -jid $bareJid -> Location
#     Ask a contact's node for its location now, keep and announce it, and
#     subscribe to the node when we may read it (below, ejabberd).
#
# tacky listen geoloc <Changed> -acc $acc $command
#     -jid -active -lat -lon -accuracy -text -locality -country -timestamp
#     -received
#
# PRIVACY. A location is never published at the server's default access
# model (presence, which shows it to every contact who sees our presence).
# Every publish -- a location or the empty one that stops it -- goes through
# pubsub.tcl publishPrivate with publish-options access_model=whitelist and
# persist_items, so the server either keeps the node a whitelist or refuses
# the item (a node that exists under another model is reconfigured to the
# whitelist first and the item published only then; publishPrivate never
# falls back to a bare publish). Publishing is refused, with nothing
# written, when the server is known to have no PEP, when its PEP does not
# say it takes publish-options (unknown included: a server ignoring the
# options would publish at its default model), or with no stream. The
# whitelist itself is not looked for among the features: neither Prosody
# 13 nor ejabberd 26.09 names pubsub#access-whitelist though both keep
# whitelist nodes, and publish-options is what holds a server to it -- one
# that cannot make the node a whitelist answers precondition-not-met, the
# reconfiguration publishPrivate then asks is refused, and nothing is
# published (XEP-0060 §7.1.5). The readers are the
# node's member affiliations: before each publish the node's affiliations
# are read and the JIDs of the allowed list added as members (our own
# owner affiliation untouched); a member no longer listed is taken off by
# deleting the node and publishing afresh (SyncAllowed says why). A node that
# does not exist yet (item-not-found) is created by the publish itself as a
# whitelist with no members, the list is applied, and the item published
# again so the members are notified. A server that cannot read or set
# affiliations fails the publish: the item never goes out to a list it
# cannot control. A change of the list made with no stream is applied at
# the next sign-in (geoloc_allowed_dirty) and before any publish.
# What the user said last wins: a publish or a list change still waiting on
# the server when a later publish or stop is called sends no location after
# it (Epoch), so `stop` is never overtaken by the location it stopped.
#
# Receiving: +notify is in our caps, so the server sends the locations we
# are allowed to read, and our own from our other devices. An event is
# taken from our own account or a roster contact (pubsub.tcl -contacts),
# its newest item only. An item with no valid lat and lon (decimal degrees
# in range) is ignored; an empty <geoloc/>, a retraction, a purge or a
# deletion is "no location now" (one done while we were away is learnt
# after the next sign-in: pubsub.tcl keeps, since 1.2.10). The last location
# per bare JID is kept in the account's store (pep_items) with when it was
# received, so it survives a restart; <Changed> goes out when it changes.
# The timestamp is the publisher's own word (XEP-0082 DateTime, 0 when
# missing or invalid).
#
# ejabberd 26.09 sends a whitelist node's notifications to its subscribers
# only, never to members through +notify (Prosody 13 does both), so there a
# contact's location arrives live only once we subscribed to its node:
# `fetch` reads the node and, when the read is allowed, subscribes our bare
# JID to it (XEP-0060 §6.1). A read refused (forbidden, not-authorized,
# item-not-found, ...) means we may not see a location there now: the one
# kept for that JID is forgotten. A publisher deleting its node (as ours
# does to take a reader off) ends the subscription; the next `fetch` makes
# it again if we are still allowed.

tacky::type tacky_geoloc {
    typevariable NS http://jabber.org/protocol/geoloc
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable NS_OWNER http://jabber.org/protocol/pubsub#owner
    typevariable PUBLISH_OPTIONS http://jabber.org/protocol/pubsub#publish-options
    # What every publish of ours carries (publishPrivate).
    typevariable FIELDS {pubsub#persist_items true pubsub#access_model whitelist}
    # The text fields, each cut at MaxText characters when read.
    typevariable TEXTS {text locality country}
    typevariable MaxText 1024

    variable client
    # 1 while our own delete of the node (SyncAllowed, to take a reader
    # off) waits for its answer: the <delete/> event the server pushes us
    # for it (Prosody 13 does) is ours, not "no location now".
    variable Deleting 0
    # Bumped by every publish and stop: what the user said last. A chain
    # still in flight from before (a publish waiting on the list, a list
    # change about to send the location out again) finds it moved on and
    # sends nothing, so a stop is never overtaken by a stale location.
    variable Epoch 0
    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NS -contacts [mymethod OnNotification]
        $client pubsub keeps $NS
        $client caps addFeature $NS+notify
        $client bus subscribe $self pubsub:<OwnInfo> [mymethod OnOwnInfo]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler $NS}
    }

    # -- the gate -------------------------------------------------------------

    # Why a publish may not go out now, or "".
    method Refusal {} {
        if {[$client conn state] ne "connected"} {
            return "Not connected"
        }
        if {[$client pubsub pep] eq "unsupported"} {
            return "The server offers no PEP service"
        }
        if {[$client pubsub ownFeature $PUBLISH_OPTIONS] ne "supported"} {
            return "The server does not say it takes publish-options, so the location\
                could not be kept to the allowed list; not published"
        }
        return ""
    }

    # -- publishing -----------------------------------------------------------

    method publish {args} {
        set loc [CheckLocation $args]
        if {![dict exists $args -timestamp] || [dict get $args -timestamp] in {"" 0}} {
            dict set loc timestamp [tacky::clock microseconds]
        } else {
            set ts [dict get $args -timestamp]
            if {![string is entier -strict $ts] || $ts < 0} {
                error "geoloc publish: -timestamp must be microseconds since the epoch"
            }
            dict set loc timestamp $ts
        }
        # The wire carries whole seconds: kept as the server's echo reads.
        dict set loc timestamp [expr {[dict get $loc timestamp] / 1000000 * 1000000}]
        set why [$self Refusal]
        if {$why ne ""} { error "geoloc publish: $why" }
        incr Epoch
        $self Share $loc $Epoch [dict getdef $args -command ""] [tacky_onerror $client geoloc publish \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    method stop {args} {
        set why [$self Refusal]
        if {$why ne ""} { error "geoloc stop: $why" }
        incr Epoch
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client geoloc stop \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $client pubsub publishPrivate $NS [ItemFor ""] $FIELDS \
            [mymethod OnPublished "" 0 $command $onerror $Epoch]
    }

    # The list first, then the item (the header). $epoch is the publish's
    # (or the list change's) Epoch: a later publish or stop overtakes it.
    method Share {loc epoch command onerror} {
        $self SyncAllowed [mymethod OnSynced $loc $epoch $command $onerror]
    }

    # Whether a chain started at $epoch was overtaken by a later publish or
    # stop; its caller hears so and nothing more is sent for it.
    method Overtaken {epoch onerror} {
        if {$epoch == $Epoch} { return 0 }
        if {$onerror ne ""} {
            {*}$onerror "A later publish or stop came first; this location was not published"
        }
        return 1
    }

    method OnSynced {loc epoch command onerror outcome} {
        if {[$self Overtaken $epoch $onerror]} return
        lassign $outcome status why
        switch -- $status {
            error {
                if {$onerror ne ""} {
                    {*}$onerror "Could not set who may read the location ($why); not published"
                }
            }
            absent - deleted {
                $client pubsub publishPrivate $NS [ItemFor $loc] $FIELDS \
                    [mymethod OnPublished $loc 1 $command $onerror $epoch]
            }
            default {
                $client pubsub publishPrivate $NS [ItemFor $loc] $FIELDS \
                    [mymethod OnPublished $loc 0 $command $onerror $epoch]
            }
        }
    }

    method OnPublished {loc resync command onerror epoch stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            if {$onerror ne ""} {
                {*}$onerror "Could not publish the location: [ErrorText $stanza]"
            }
            return
        }
        if {$resync} {
            # The publish made the node, a whitelist with no members: the
            # list goes on it now, and the item again so they hear of it.
            $self SyncAllowed [mymethod OnResynced $loc $epoch $command $onerror]
            return
        }
        $self Remember [$self Me] $loc
        if {$command ne ""} { {*}$command "" }
    }

    method OnResynced {loc epoch command onerror outcome} {
        if {[$self Overtaken $epoch $onerror]} return
        lassign $outcome status why
        if {$status ne "ok"} {
            # Kept to us alone: the node is a whitelist with no member (or,
            # for {deleted}, a list changed meanwhile: gone again).
            if {$onerror ne ""} {
                {*}$onerror "Could not set who may read the location ($why)"
            }
            return
        }
        $client pubsub publishPrivate $NS [ItemFor $loc] $FIELDS \
            [mymethod OnPublished $loc 0 $command $onerror $epoch]
    }

    # -- the allowed list -----------------------------------------------------

    method AllowedList {} {
        set raw ""
        catch {set raw [$client setting get -key geoloc_allowed]}
        if {[catch {llength $raw}]} { return {} }
        return $raw
    }

    tackymethod allowed {args} {
        $self AllowedList
    }

    method set_allowed {args} {
        set me [$self Me]
        set jids {}
        foreach j [dict getdef $args -jids {}] {
            if {![jid valid $j] || [jid username $j] eq "" || [jid resource $j] ne ""} {
                error "geoloc set_allowed: \"$j\" is not a bare JID"
            }
            set j [jid norm $j]
            if {$j eq $me || $j in $jids} continue
            lappend jids $j
        }
        set jids [lsort $jids]
        set before [$self AllowedList]
        $client setting set -key geoloc_allowed -value $jids
        $client setting set -key geoloc_allowed_dirty -value 1
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client geoloc set_allowed \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        if {[$client conn state] ne "connected" || [$client pubsub pep] eq "unsupported"} {
            # Applied at the next sign-in, and before any publish.
            if {$command ne ""} { {*}$command "" }
            return
        }
        set added [lmap j $jids { if {$j in $before} continue; set j }]
        $self SyncAllowed [mymethod OnAllowedSynced $added $Epoch $command $onerror]
    }

    method OnAllowedSynced {added epoch command onerror outcome} {
        lassign $outcome status why
        if {$status eq "error"} {
            if {$onerror ne ""} {
                {*}$onerror "Could not set who may read the location: $why"
            }
            return
        }
        $self AfterListChange $status $added $epoch
        if {$command ne ""} { {*}$command "" }
    }

    # The list is on the node: the location we share goes out again for the
    # JIDs added, so they see where we are now and not at our next move; and
    # after a node deleted to take readers off (SyncAllowed), the location
    # is published afresh, to the list alone. Nothing is published for a
    # location stopped or never shared, nor when a publish or stop came
    # after the list change ($epoch, Epoch's then): that one has the last
    # word, and a stop overtaken by the location it stopped would publish
    # it again (interop#1 S8).
    method AfterListChange {status added epoch} {
        if {$epoch != $Epoch} return
        set own [$self Stored [$self Me]]
        if {$own eq "" || [$self Refusal] ne ""} return
        set loc [dict get $own loc]
        if {$status eq "deleted"} {
            $self Share $loc $epoch "" [list apply {{m} { jlog warn "geoloc: $m" }}]
        } elseif {$status eq "ok" && [llength $added]} {
            $client pubsub publishPrivate $NS [ItemFor $loc] $FIELDS {}
        }
    }

    # A list changed with no stream reaches the node once we know our PEP.
    method OnOwnInfo {args} {
        set dirty 0
        catch {set dirty [$client setting get -key geoloc_allowed_dirty]}
        if {![string is true -strict $dirty]} return
        if {[dict getdef $args -pep unknown] eq "unsupported"} return
        $self SyncAllowed [mymethod OnDirtySynced $Epoch]
    }

    method OnDirtySynced {epoch outcome} {
        lassign $outcome status why
        if {$status eq "error"} {
            jlog warn "geoloc: the allowed list was not applied: $why"
            return
        }
        $self AfterListChange $status {} $epoch
    }

    # Make the node's readers the allowed list. $command hears {ok} (the
    # list is on the node), {absent} (no node: nothing to apply to),
    # {deleted} (the node had a reader to take off and was deleted, see
    # below) or {error TEXT}. The list is clean (geoloc_allowed_dirty 0)
    # after ok and deleted; after absent it stays to be applied.
    #
    # Members are added as affiliations. A reader is never taken off by an
    # affiliation alone: on ejabberd 26.09 a reader's own XEP-0060
    # subscription to the node outlives its affiliation set to none, and to
    # outcast too, and its notifications keep coming (seen on the rig,
    # 2026-10-12). So a node with a member no longer listed is deleted,
    # which ends every subscription to it on every server, and the caller
    # publishes afresh (a publish makes the node anew, a whitelist the list
    # is then applied to).
    method SyncAllowed {command} {
        $client iq request -type get -to [$self Me] \
            -payload [j pubsub -ns $NS_OWNER { j affiliations -node $::tacky_geoloc::NS }] \
            -command [mymethod OnAffiliations $command]
    }

    method OnAffiliations {command stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            if {[dict get [stanza_error $stanza] condition] eq "item-not-found"} {
                # No node to apply the list to: it stays to be applied
                # (geoloc_allowed_dirty) when one is made.
                {*}$command absent
                return
            }
            {*}$command [list error [ErrorText $stanza]]
            return
        }
        set me [$self Me]
        set members {}
        xsearch $stanza pubsub affiliations affiliation -script a {
            set who [xsearch $a -get @jid]
            if {[jid valid $who] && [xsearch $a -get @affiliation] in {member publisher publish-only}} {
                set who [jid norm [jid bare $who]]
                if {$who ne $me} { lappend members $who }
            }
        }
        set want [$self AllowedList]
        foreach j $members {
            if {$j ni $want} {
                set Deleting 1
                $client iq request -type set -to $me \
                    -payload [j pubsub -ns $NS_OWNER { j delete -node $::tacky_geoloc::NS }] \
                    -command [mymethod OnDeleted $command]
                return
            }
        }
        set changes {}
        foreach j $want {
            if {$j ni $members} { lappend changes $j member }
        }
        if {![llength $changes]} {
            $self Clean
            {*}$command ok
            return
        }
        $client iq request -type set -to $me -payload [j pubsub -ns $NS_OWNER {
            j affiliations -node $::tacky_geoloc::NS {
                foreach {who aff} $changes {
                    j affiliation -jid $who -affiliation $aff
                }
            }
        }] -command [mymethod OnAffiliationsSet $command]
    }

    method OnDeleted {command stanza} {
        set Deleting 0
        if {[xsearch $stanza -get @type] eq "error"
                && [dict get [stanza_error $stanza] condition] ne "item-not-found"} {
            {*}$command [list error "the node could not be deleted to take a reader off: [ErrorText $stanza]"]
            return
        }
        $self Clean
        {*}$command deleted
    }

    method OnAffiliationsSet {command stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            {*}$command [list error [ErrorText $stanza]]
            return
        }
        $self Clean
        {*}$command ok
    }

    method Clean {} {
        catch {$client setting set -key geoloc_allowed_dirty -value 0}
    }

    proc ErrorText {stanza} {
        set err [stanza_error $stanza]
        set text [dict get $err text]
        if {$text eq ""} { set text [dict get $err condition] }
        return $text
    }

    # -- the item -------------------------------------------------------------

    # The checked location of a publish's arguments: {lat lon accuracy text
    # locality country}, accuracy "" when not given.
    proc CheckLocation {args_} {
        foreach {k lo hi} {lat -90 90 lon -180 180} {
            if {![dict exists $args_ -$k]} { error "geoloc: -$k is required" }
            set v [dict get $args_ -$k]
            if {![string is double -strict $v] || [catch {expr {double($v)}} v]
                    || $v != $v || $v < $lo || $v > $hi} {
                error "geoloc: -$k must be decimal degrees in $lo..$hi"
            }
            set $k $v
        }
        set acc [dict getdef $args_ -accuracy ""]
        if {$acc ne ""} {
            if {![string is double -strict $acc] || [catch {expr {double($acc)}} acc]
                    || $acc != $acc || $acc < 0 || $acc > 1e9} {
                error "geoloc: -accuracy must be metres, 0 or more"
            }
        }
        set loc [dict create lat $lat lon $lon accuracy $acc]
        foreach k $TEXTS { dict set loc $k [string trim [dict getdef $args_ -$k ""]] }
        return $loc
    }

    # The <item/> for a location dict, or for "" the empty <geoloc/>.
    proc ItemFor {loc} {
        j item -id current {
            j geoloc -ns $::tacky_geoloc::NS {
                if {$loc ne ""} {
                    if {[dict get $loc accuracy] ne ""} { j accuracy -body [dict get $loc accuracy] }
                    if {[dict get $loc country] ne ""} { j country -body [dict get $loc country] }
                    j lat -body [dict get $loc lat]
                    if {[dict get $loc locality] ne ""} { j locality -body [dict get $loc locality] }
                    j lon -body [dict get $loc lon]
                    if {[dict get $loc text] ne ""} { j text -body [dict get $loc text] }
                    if {[dict getdef $loc timestamp 0] > 0} {
                        j timestamp -body [clock format [expr {[dict get $loc timestamp] / 1000000}] \
                            -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                    }
                }
            }
        }
    }

    # A received <geoloc/> as a location dict, "" for an empty one, or
    # "invalid" for one with no usable lat and lon.
    proc ParseGeoloc {node} {
        if {![llength [dict get $node children]]} { return "" }
        set loc [geoloc_parse $node]
        if {$loc eq ""} { return invalid }
        set stamp [string trim [xsearch $node timestamp -get body]]
        set ts [expr {$stamp eq "" ? "" : [ParseTimestamp $stamp]}]
        dict set loc timestamp [expr {$ts eq "" ? 0 : $ts}]
        foreach k {locality country} {
            set v [string trim [xsearch $node $k -get body]]
            dict set loc $k [string range $v 0 [expr {$MaxText - 1}]]
        }
        return $loc
    }

    # -- receiving --------------------------------------------------------------

    method OnNotification {stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        set event [lindex [xsearch $stanza event] 0]
        if {$Deleting && $from eq [$self Me] && [llength [xsearch $event delete]]} {
            jlog debug "geoloc: our own node delete's event, not a stop"
            return
        }
        if {[llength [xsearch $event purge]] || [llength [xsearch $event delete]]
                || [llength [xsearch $event items retract]]} {
            $self Remember $from ""
            return
        }
        set item [lindex [xsearch $event items item] end]
        if {$item eq ""} return
        set node [lindex [xsearch $item geoloc -ns $NS] 0]
        if {$node eq ""} {
            jlog debug "geoloc: ignoring an item from '$from' with no <geoloc xmlns='$NS'/>"
            return
        }
        set loc [ParseGeoloc $node]
        if {$loc eq "invalid"} {
            jlog debug "geoloc: ignoring a location from '$from' with no valid lat and lon"
            return
        }
        $self Remember $from $loc
    }

    # -- the store ----------------------------------------------------------------

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    # Keep a JID's location ("" for none) and announce a change.
    method Remember {jid loc} {
        set old [$self Stored $jid]
        if {$old eq "" && $loc eq ""} return
        if {$old ne "" && $loc ne "" && [Canon [dict get $old loc]] eq [Canon $loc]} return
        set acc [$client account_id]
        set at [tacky::clock milliseconds]
        if {$loc eq ""} {
            [$client store] commit [list [::tacky::core::storage::op_pep_remove $acc $jid $NS current]]
        } else {
            [$client store] commit [list [::tacky::core::storage::op_pep_put $acc $jid $NS current \
                [encoding convertto utf-8 $loc] $at]]
        }
        set e [Entry $jid $loc $at]
        $client emit geoloc <Changed> -jid $jid -active [dict get $e active] \
            -lat [dict get $e lat] -lon [dict get $e lon] -accuracy [dict get $e accuracy] \
            -text [dict get $e text] -locality [dict get $e locality] \
            -country [dict get $e country] -timestamp [dict get $e timestamp] \
            -received [dict get $e received]
    }

    # {loc DICT at MS} as stored for a JID, "" for none.
    method Stored {jid} {
        foreach {pub payload at} [[$client store] pep_node_items [$client account_id] $NS current] {
            if {$pub ne $jid} continue
            set loc [Decode $payload]
            if {$loc eq ""} { return "" }
            return [dict create loc $loc at $at]
        }
        return ""
    }

    # A location dict in one key order, to compare ours with its echo.
    proc Canon {loc} {
        lsort -stride 2 -index 0 $loc
    }

    proc Decode {payload} {
        set loc [encoding convertfrom utf-8 $payload]
        if {[catch {dict size $loc}] || ![dict exists $loc lat] || ![dict exists $loc lon]} {
            return ""
        }
        return $loc
    }

    # The wire's Location for a JID: active 0 with empty fields for none.
    proc Entry {jid loc at} {
        set e [dict create jid $jid active 0 lat "" lon "" accuracy "" text "" \
            locality "" country "" timestamp 0 received 0]
        if {$loc eq ""} { return $e }
        dict set e active 1
        foreach k {lat lon accuracy text locality country} {
            dict set e $k [dict getdef $loc $k ""]
        }
        dict set e timestamp [dict getdef $loc timestamp 0]
        dict set e received [expr {$at * 1000}]
        return $e
    }

    tackymethod get {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set s [$self Stored $jid]
        if {$s eq ""} { return [Entry $jid "" 0] }
        Entry $jid [dict get $s loc] [dict get $s at]
    }

    method fetch {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        if {![jid valid $jid] || [jid username $jid] eq ""} {
            error "geoloc fetch: \"$jid\" is not a bare JID"
        }
        $client iq request -type get -to $jid \
            -payload [j pubsub -ns $NS_PUBSUB { j items -node $::tacky_geoloc::NS -max_items 1 }] \
            -command [mymethod OnFetched $jid [dict getdef $args -command ""] \
                [tacky_onerror $client geoloc fetch \
                        [dict getdef $args -command ""] [dict getdef $args -onerror ""]]]
    }

    method OnFetched {jid command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            set condition [dict get [stanza_error $stanza] condition]
            if {$condition in {remote-server-timeout remote-server-not-found
                    service-unavailable internal-server-error}} {
                if {$onerror ne ""} {
                    {*}$onerror "Could not fetch the location of $jid: [ErrorText $stanza]"
                }
                return
            }
            # Not ours to read (now): nothing kept for it either.
            $self Remember $jid ""
            if {$command ne ""} { {*}$command [Entry $jid "" 0] }
            return
        }
        set item [lindex [xsearch $stanza pubsub items item] end]
        set node [expr {$item eq "" ? "" : [lindex [xsearch $item geoloc -ns $NS] 0]}]
        set loc [expr {$node eq "" ? "" : [ParseGeoloc $node]}]
        if {$loc ne "invalid"} { $self Remember $jid $loc }
        # Allowed to read: subscribed, so the next change comes on a server
        # that tells a whitelist's readers by subscription alone.
        if {$jid ne [$self Me]} {
            set me [$self Me]
            $client iq request -type set -to $jid \
                -payload [j pubsub -ns $NS_PUBSUB { j subscribe -node $::tacky_geoloc::NS -jid $me }] \
                -command [list apply {{jid st} {
                    if {[xsearch $st -get @type] eq "error"} {
                        jlog debug "geoloc: no subscription to $jid's location node"
                    }
                }} $jid]
        }
        if {$command ne ""} { {*}$command [$self get -jid $jid] }
    }

    tackymethod list {args} {
        set out {}
        foreach {pub payload at} [[$client store] pep_node_items [$client account_id] $NS current] {
            set loc [Decode $payload]
            if {$loc eq ""} continue
            lappend out [Entry $pub $loc $at]
        }
        return $out
    }
}

# The XEP-0080 location a <geoloc/> carries: {lat lon accuracy text} with
# lat and lon decimal degrees in range and accuracy metres ("" when absent
# or not a number), or "" when lat or lon is missing or invalid. Shared by
# the PEP node (geoloc.tcl) and a location sent in a message (message.tcl).
proc geoloc_parse {node} {
    set out {}
    foreach {k lo hi} {lat -90 90 lon -180 180} {
        set v [string trim [xsearch $node $k -get body]]
        if {![string is double -strict $v] || [catch {expr {double($v)}} v]
                || $v != $v || $v < $lo || $v > $hi} {
            return ""
        }
        dict set out $k $v
    }
    set acc [string trim [xsearch $node accuracy -get body]]
    if {![string is double -strict $acc] || [catch {expr {double($acc)}} acc]
            || $acc != $acc || $acc < 0 || $acc > 1e9} {
        set acc ""
    }
    dict set out accuracy $acc
    dict set out text [string range [string trim [xsearch $node text -get body]] 0 1023]
    # Since 1.1.5, a venue's fields (content-spec.md §1.2): its name
    # (<description/>), the address in parts, and a page about it (http or
    # https only), each cut at 256 characters; absent when not given.
    foreach k {description street locality postalcode country} {
        set v [string range [string trim [xsearch $node $k -get body]] 0 255]
        if {$v ne ""} { dict set out $k $v }
    }
    set uri [string range [string trim [xsearch $node uri -get body]] 0 2047]
    if {[regexp -nocase {^https?://\S+$} $uri]} { dict set out uri $uri }
    return $out
}
