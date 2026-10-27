# tacky_pubsub - dispatches XEP-0060 PubSub event stanzas to per-node
# handlers, knows what our own PEP service offers, and publishes for the
# modules that keep data there.
#
# Other modules register a handler for a node URI in their constructor:
#     $client pubsub handler urn:xmpp:avatar:metadata [mymethod OnNotification]
# and unregister in their destructor:
#     $client pubsub unhandler urn:xmpp:avatar:metadata
#
# Nodes whose events are only meaningful from the account's own PEP
# service (e.g. bookmarks) register with -own-only; events for them from
# any other sender are dropped before dispatch:
#     $client pubsub handler urn:xmpp:bookmarks:1 -own-only [mymethod OnNotification]
#
# Nodes a contact publishes for us to show (an avatar's metadata, a nick)
# register with -contacts: an event for them is taken from our own account
# or from a JID in our roster, and dropped from anyone else. A server sends
# a contact's PEP to its subscribers, but nothing stops a stranger sending
# us a message with an <event/> in it, and its nick or avatar would then
# be filed for its JID as though it were a contact's (a name and picture
# the chat list shows on that stranger's first message). On a client, an
# event from a JID the store does not hold, arriving before the session's
# roster fetch has landed, waits for it (at most MaxHeld) and is judged
# then: the last items the server pushes on our initial presence come
# ahead of the roster, and a store without one yet has every contact a
# stranger. A fetch that fails (roster:<Unavailable>) ends the wait too, and
# what waited is judged by the stored roster.
#
# A node whose own module knows better who may publish to us registers
# with -allowed CMD: an event is taken from our own account, or when
# `{*}CMD bareFrom` says 1, judged (and held before the roster) as -contacts
# is. OMEMO's device lists do (omemo.tcl DevicelistFrom): a roster contact
# with a subscription, a transport's user, a member of a room of ours.
#     $client pubsub handler $node -allowed [mymethod DevicelistFrom] [mymethod OnEvent]
#
# Events from a full JID are dropped for every node: PEP publishes from the
# bare JID. An event with no `from` is our own account's (RFC 6120 §8.1.2.1),
# and reaches the handler with our bare JID filled in.
#
# An <event/> may carry several children -- <items/>, <purge/>, <delete/>,
# <configuration/> (XEP-0060 §7.1.2, §8.5, §8.4, §8.2.3), one or more, for
# one node or several -- and more than one <event/> may ride one message.
# Each child is handed to its node's handler on its own, as a copy of the
# stanza whose one <event/> holds just that child, so a handler reads
# `event items item`, `event purge` or `event delete` exactly as before and
# never sees another node's items.
#
# Sits in the client.tcl message dispatch chain between muc and message:
# returns 1 if the stanza was a PubSub event with a registered handler
# (claiming the stanza), 0 otherwise.
#
# Our own PEP service (XEP-0163 §6.1, XEP-0223 §4): on every fresh <Ready>
# the account's bare JID is asked for its disco#info, once for every module:
#     $client pubsub pep                  -> unknown|supported|unsupported
#                                            (a pubsub/pep identity)
#     $client pubsub ownFeature $var      -> unknown|supported|unsupported
#     $client pubsub ownFeatures          -> every feature named, {} until then
#     bus pubsub:<OwnInfo> -pep P -features {...}   when the answer lands
#                                            (-pep unknown -features {} for
#                                            an answer that says neither)
#
# Publishing (for the modules that write PEP; the answer stanza, or a
# synthesised error one, goes to $command as an `iq request -command` does):
#     $client pubsub publishItem $node $itemNode $fields $command
#         An item with publish-options $fields ({var value ...}, "" for none).
#         Refused without a wire write once the server is known to lack PEP.
#         A precondition-not-met is recovered as below; a node asking
#         access_model open (OMEMO's keys, stickers) goes out without
#         options even when the server will not take our configuration.
#     $client pubsub publishPrivate $node $itemNode $fields $command
#         XEP-0223 private storage: $fields must carry access_model whitelist
#         and persist_items. Refused once the server is known to lack PEP or
#         publish-options (§4: private data MUST NOT be stored then). A
#         precondition-not-met (a node that exists with another
#         configuration, or a server that does not take max_items=max) is
#         recovered by configuring the node to $fields -- max_items falling
#         back to a number the server takes, our fields alone when the
#         node's form cannot be read -- and publishing again with the
#         configuration the node now has; bare only when that is refused
#         too, after the server took our configuration (MongooseIM refuses
#         publish-options on every existing node), never before, so the
#         node never goes out at the server's default access model.
#     Every publish of ours with publish-options goes through one of the
#     two (see "publishing" below).
#
# Encrypted items (XEP-0477 Pubsub Targeted Encryption, pte.tcl), for a
# module that keeps an item no one but its readers should see; internal,
# no host reaches them:
#     $client pubsub encryptItem $type $node $itemId $payload ?$target?
#         -> the <encrypted xmlns='urn:xmpp:pte:0'/> to publish as item
#         $itemId of $node in $payload's place. $type urn:tacky:sealed:1
#         seals to the account's own devices (pte_seal sealFor; an error
#         {TACKY_PTE NO_IDENTITY} without an OMEMO identity); urn:xmpp:omemo:2
#         encrypts to $target's devices and ours (omemo encrypt_item; $target
#         defaults to our own bare JID; its TACKY_OMEMO_NOT_READY / TERMINAL
#         errors). Any other type is {TACKY_PTE UNSUPPORTED}.
#     $client pubsub openItem $node $itemNode ?$owner?
#         -> {type T by B payload P} for an item of $node on $owner's service
#         (our own by default) whose payload is a PTE element, P the payload
#         node it decrypts to; dispatched on `type` to the same two. An
#         OMEMO 2 item opens once per device (the ratchet moves on; a second
#         open is an error), so its reader keeps what it read. An error,
#         {TACKY_PTE ...} or the mechanism's own, for an item that is no PTE
#         item, one refused, or one that does not open here.
#
# Generic subscribe/unsubscribe/subscriptions are not offered: every node
# libtacky reads is PEP, which delivers through +notify filtered
# notifications (XEP-0163 §4.3) and our own nodes' events unasked, and no
# host has a pubsub service of its own to browse.

snit::type tacky_pubsub {
    option -client -readonly yes

    typevariable NS http://jabber.org/protocol/pubsub
    typevariable NS_EVENT http://jabber.org/protocol/pubsub#event
    typevariable NS_OWNER http://jabber.org/protocol/pubsub#owner
    typevariable NS_ERRORS http://jabber.org/protocol/pubsub#errors
    typevariable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas
    typevariable PUBLISH_OPTIONS http://jabber.org/protocol/pubsub#publish-options
    # The children of <event/> a handler is handed.
    typevariable EVENT_KINDS {items purge delete configuration}
    # max_items for a node that should hold "every item" when the server
    # does not take `max` (XEP-0060 §16.4.1 allows it; not every server does).
    typevariable MaxItemsFallback 1000

    variable client
    variable PubSubHandlers
    # node -> whose events it takes: any, own (-own-only), contacts,
    # allowed (-allowed, its command in Allowed).
    variable OwnOnly
    variable Allowed
    variable Pep unknown
    variable OwnFeatures {}
    variable OwnKnown 0

    # A client's roster as this session fetched it: 0 until the fetch has
    # landed (roster <Changed> -action clear), and again from a disconnect.
    # A -contacts event from a JID the store does not hold is kept in Held,
    # {node handler-stanza}, oldest first, until then and judged again: the
    # server sends a contact's last items the moment our initial presence
    # names their +notify, ahead of the roster fetch, and on a store with no
    # roster yet (a first sign-in) they were taken for a stranger's and
    # never sent again. A component has no roster; it judges at once.
    variable RosterKnown 1
    variable Held {}
    typevariable MaxHeld 256

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        array set PubSubHandlers {}
        array set OwnOnly {}
        array set Allowed {}
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        if {[$client kind] eq "client"} {
            set RosterKnown 0
            $client bus subscribe $self roster:<Changed> [mymethod OnRosterChanged]
            $client bus subscribe $self roster:<Unavailable> [mymethod OnRosterUnavailable]
        }
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    method OnMessage {stanza} {
        set parts {}
        set others {}
        foreach child [dict get $stanza children] {
            if {[dict get $child tag] ne "event" || [dict get $child ns] ne $NS_EVENT} {
                lappend others $child
                continue
            }
            foreach sub [dict get $child children] {
                if {[dict get $sub tag] ni $EVENT_KINDS} continue
                set node [expr {[dict exists $sub attrs node]
                    ? [dict get $sub attrs node] : ""}]
                if {$node eq "" || ![info exists PubSubHandlers($node)]} continue
                lappend parts $node [dict replace $child children [list $sub]]
            }
        }
        if {[llength $parts] == 0} { return 0 }
        # A bounce (type error) carries back an event OUR service sent: the
        # node and items are ours, not the sender's, and would be filed as
        # its. MongooseIM bounces a notification to a resource gone
        # offline this way, from that full JID (service-unavailable).
        if {[xsearch $stanza -get @type] eq "error"} {
            jlog debug "Ignoring a bounced [lindex $parts 0] event from\
                '[xsearch $stanza -get @from]'"
            return 1
        }
        # A PEP service is a bare JID (XEP-0163 §4), and the handlers file
        # an event under the bare JID it came from: one from a full JID - a
        # room occupant's private message, say - would be written for the
        # room, or for a contact by any of its resources.
        set from [xsearch $stanza -get @from]
        if {$from ne "" && (![jid valid $from] || [jid resource $from] ne "")} {
            jlog error "Dropping [lindex $parts 0] event from full JID '$from'" -stanza $stanza
            return 1
        }
        if {$from eq ""} {
            set from [jid norm [jid bare [$client cget -jid]]]
            dict set stanza attrs from $from
        }
        foreach {node event} $parts {
            # The handler may have gone with an earlier part's work, and
            # OwnOnly with it.
            if {![info exists PubSubHandlers($node)]} continue
            if {$OwnOnly($node) eq "own" && ![jid fromMe $from [$client cget -jid]]} {
                jlog error "Dropping $node event from '$from'" -stanza $stanza
                continue
            }
            set out [dict replace $stanza children [list {*}$others $event]]
            if {$OwnOnly($node) in {contacts allowed} && ![$self Admits $node $from]} {
                if {!$RosterKnown && [llength $Held] < $MaxHeld} {
                    lappend Held [list $node $out]
                    continue
                }
                jlog inform "Dropping $node event from '$from', not a contact"
                continue
            }
            {*}$PubSubHandlers($node) $out
        }
        return 1
    }

    # Whether a -contacts or -allowed node takes an event from $from.
    method Admits {node from} {
        if {[info exists OwnOnly($node)] && $OwnOnly($node) eq "allowed"} {
            if {[jid fromMe $from [$client cget -jid]]} { return 1 }
            if {[catch {{*}$Allowed($node) [jid norm [jid bare $from]]} ok]} {
                jlog error "pubsub $node: who may publish could not be told for '$from': $ok"
                return 0
            }
            return [expr {$ok eq "1"}]
        }
        $self IsContact $from
    }

    method IsContact {from} {
        expr {[jid fromMe $from [$client cget -jid]]
            || (![catch {$client roster itemOf $from} item] && $item ne "")}
    }

    # The session's roster is in: what waited for it is judged now, in the
    # order it came.
    method OnRosterChanged {args} {
        if {[dict getdef $args -action ""] ne "clear"} return
        $self ReleaseHeld
    }

    # The session's roster fetch failed (roster.tcl OnResult): nothing more
    # is coming this session, so what waited is judged by the stored roster.
    method OnRosterUnavailable {args} {
        $self ReleaseHeld
    }

    method ReleaseHeld {} {
        set RosterKnown 1
        set held $Held
        set Held {}
        foreach entry $held {
            lassign $entry node out
            set from [xsearch $out -get @from]
            if {![info exists PubSubHandlers($node)]} continue
            if {![$self Admits $node $from]} {
                jlog inform "Dropping $node event from '$from', not a contact"
                continue
            }
            {*}$PubSubHandlers($node) $out
        }
    }

    # handler $node ?-own-only|-contacts|-allowed CMD? $command
    method handler {node args} {
        set from any
        unset -nocomplain Allowed($node)
        switch -- [lindex $args 0] {
            -own-only { set from own; set args [lrange $args 1 end] }
            -contacts { set from contacts; set args [lrange $args 1 end] }
            -allowed {
                set from allowed
                set Allowed($node) [lindex $args 1]
                set args [lrange $args 2 end]
            }
        }
        set PubSubHandlers($node) [lindex $args 0]
        set OwnOnly($node) $from
    }

    method unhandler {node} {
        unset -nocomplain PubSubHandlers($node)
        unset -nocomplain OwnOnly($node)
        unset -nocomplain Allowed($node)
    }

    # -- our own PEP service ------------------------------------------------

    method OnReady {args} {
        set Pep unknown
        set OwnFeatures {}
        set OwnKnown 0
        $client iq request -type get \
            -to [jid bare [$client cget -jid]] \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod OnOwnInfo]
    }

    method OnDisconnect {args} {
        set Pep unknown
        set OwnFeatures {}
        set OwnKnown 0
        if {[$client kind] eq "client"} {
            set RosterKnown 0
            set Held {}
        }
    }

    method OnOwnInfo {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            # Only an answer that says "nothing here" is a no; a timeout
            # leaves it unknown, and publishing is still tried. The modules
            # waiting on the answer still hear that it came (-pep unknown):
            # bookmarks fetches its list then, from the store it last used.
            set condition [dict get [stanza_error $stanza] condition]
            if {$condition ni {feature-not-implemented service-unavailable item-not-found}} {
                $client bus publish pubsub:<OwnInfo> -pep unknown -features {}
                return
            }
            set Pep unsupported
            set OwnKnown 1
        } else {
            set pep 0
            xsearch $stanza query identity -script i {
                if {[xsearch $i -get @category] eq "pubsub"
                        && [xsearch $i -get @type] eq "pep"} { set pep 1 }
            }
            set feats {}
            xsearch $stanza query feature -script f {
                set var [xsearch $f -get @var]
                if {$var ne ""} { lappend feats $var }
            }
            set Pep [expr {$pep ? "supported" : "unsupported"}]
            set OwnFeatures [lsort -unique $feats]
            set OwnKnown 1
        }
        $client bus publish pubsub:<OwnInfo> -pep $Pep -features $OwnFeatures
    }

    method pep {} { return $Pep }

    # Every feature the account's disco#info named, sorted; {} before it
    # answered.
    method ownFeatures {} { return $OwnFeatures }

    method ownFeature {var} {
        if {!$OwnKnown} { return unknown }
        return [expr {$var in $OwnFeatures ? "supported" : "unsupported"}]
    }

    # -- encrypted items (XEP-0477) -----------------------------------------

    method encryptItem {mech node itemId payload {target ""}} {
        switch -- $mech {
            urn:tacky:sealed:1 {
                set enc [$client pte_seal sealFor "$node items" $node $itemId \
                    [clock microseconds] [::tacky::core::xml::write $payload]]
                if {$enc eq ""} {
                    return -code error -errorcode {TACKY_PTE NO_IDENTITY} \
                        "no OMEMO identity to seal the item with"
                }
                return $enc
            }
            urn:xmpp:omemo:2 {
                if {$target eq ""} { set target [jid bare [$client cget -jid]] }
                return [$client omemo encrypt_item $target $payload]
            }
        }
        return -code error -errorcode {TACKY_PTE UNSUPPORTED} "no PTE mechanism $mech here"
    }

    method openItem {node itemNode {owner ""}} {
        set me [jid bare [$client cget -jid]]
        if {$owner eq ""} { set owner $me }
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc eq ""} {
            return -code error -errorcode {TACKY_PTE NONE} "the item is no PTE item"
        }
        set w [::xmpp::client::pte::unwrap $enc]
        set mech [dict get $w type]
        switch -- $mech {
            urn:tacky:sealed:1 {
                # Our own devices' seal: only on our own service.
                if {[jid norm $owner] ne [jid norm $me]} {
                    return -code error -errorcode {TACKY_PTE BY} "a sealed item on another account's service"
                }
                lassign [$client pte_seal openPte $node [xsearch $itemNode -get @id] $enc] ts xml
                if {[catch {::tacky::core::xml::parse $xml} payload]} {
                    return -code error -errorcode {TACKY_PTE MALFORMED} "the plaintext is no XML element"
                }
            }
            urn:xmpp:omemo:2 {
                set payload [$client omemo decrypt_item $enc $owner]
            }
            default {
                return -code error -errorcode {TACKY_PTE UNSUPPORTED} "no PTE mechanism $mech here"
            }
        }
        return [dict create type $mech by [dict get $w by] payload $payload]
    }

    # -- publishing ----------------------------------------------------------
    #
    # Every publish of ours with publish-options goes through here
    # (XEP-0060 §7.1.5, XEP-0223 §4): publishItem for a node anyone may
    # read or one at the server's default, publishPrivate for a whitelist
    # one. The recovery of a refusal is the same for both but for its last
    # step:
    #   1. the publish with the options;
    #   2. precondition-not-met (a node that exists with another
    #      configuration; MongooseIM's mod_pubsub_old answers it on every
    #      node that exists, matching or not): the node's form is fetched
    #      and submitted with $fields put in. A fetch the server refuses
    #      (MongooseIM answers undefined-condition at times) or a form
    #      without one of our fields gets a form of our fields alone, which
    #      a service merges with the node's configuration (§8.2.4);
    #   3. configured: the publish again with the options the node now has,
    #      and when that is refused once more, without them, since the
    #      server has just taken the configuration they ask for;
    #   4. a configuration refused: a private item is not stored (never bare
    #      to a node whose access model is not confirmed); one asking
    #      access_model open (or none: OMEMO's keys, stickers) goes out
    #      without options all the same, as the node can be no wider than
    #      what was asked, and keys left stale are worse than keys at the
    #      node's default.
    # A non-private publish refused otherwise by a service known not to take
    # publish-options at all takes the same way from step 2.

    method publishItem {node item fields command} {
        if {$Pep eq "unsupported"} {
            $self Refuse $command feature-not-implemented \
                "The server offers no PEP service"
            return
        }
        if {![llength $fields]} {
            $self SendPublish $node $item {} [list {*}$command]
            return
        }
        $self SendPublish $node $item $fields \
            [mymethod OnOptionsPublished $node $item $fields 0 $command]
    }

    method publishPrivate {node item fields command} {
        if {$Pep eq "unsupported"} {
            $self Refuse $command feature-not-implemented \
                "The server offers no PEP service"
            return
        }
        if {[$self ownFeature $PUBLISH_OPTIONS] eq "unsupported"} {
            $self Refuse $command feature-not-implemented \
                "The server cannot keep a PEP node private (no publish-options)"
            return
        }
        $self SendPublish $node $item $fields \
            [mymethod OnOptionsPublished $node $item $fields 1 $command]
    }

    # A refusal answers after the caller's own call has returned, as an iq
    # answer would.
    method Refuse {command condition text} {
        if {$command eq ""} return
        after idle [list {*}$command [ErrorStanza $condition $text]]
    }

    proc ErrorStanza {condition text} {
        j iq -type error {
            j error -type cancel {
                j $condition -ns $NS_STANZAS
                j text -ns $NS_STANZAS -body $text
            }
        }
    }

    method SendPublish {node item fields command} {
        $client iq request -type set -command $command -payload [j pubsub -ns $NS {
            j publish -node $node {
                j #as-is $item
            }
            if {[llength $fields]} {
                j publish-options {
                    j x -ns jabber:x:data -type submit {
                        j field -var FORM_TYPE -type hidden {
                            j value -body $PUBLISH_OPTIONS
                        }
                        foreach {var value} $fields {
                            j field -var $var { j value -body $value }
                        }
                    }
                }
            }
        }]
    }

    proc IsPrecondition {stanza} {
        expr {[xsearch $stanza -get @type] eq "error"
            && [llength [xsearch $stanza error precondition-not-met -ns $NS_ERRORS]]}
    }

    # A refusal for the log: its condition, and the server's text if any.
    proc ErrorWords {stanza} {
        set err [stanza_error $stanza]
        set words [dict get $err condition]
        if {[dict get $err text] ne ""} { append words ": " [dict get $err text] }
        return $words
    }

    # $fields ask for a node anyone may read (or say nothing of who may).
    proc AsksOpen {fields} {
        expr {[dict getdef $fields pubsub#access_model open] eq "open"}
    }

    # Step 1's answer.
    method OnOptionsPublished {node item fields private command stanza} {
        set recover [IsPrecondition $stanza]
        if {!$recover && !$private && [xsearch $stanza -get @type] eq "error"
                && [$self ownFeature $PUBLISH_OPTIONS] eq "unsupported"} {
            set recover 1
        }
        if {!$recover} {
            if {$command ne ""} { {*}$command $stanza }
            return
        }
        jlog inform "pubsub: $node refused its publish-options; configuring the node"
        $client iq request -type get \
            -payload [j pubsub -ns $NS_OWNER { j configure -node $node }] \
            -command [mymethod OnConfigForm $node $item $fields $private $command $stanza]
    }

    # The node's form, with $fields put in. A max_items the form's options do
    # not offer becomes the largest it does, or the fallback number. No form,
    # or one lacking a field of ours: our fields alone ($form "").
    method OnConfigForm {node item fields private command refusal stanza} {
        set formNode [xsearch $stanza pubsub configure x -ns jabber:x:data -get node]
        set form ""
        if {[xsearch $stanza -get @type] eq "error" || $formNode eq ""} {
            jlog inform "pubsub: $node configuration fetch refused\
                ([ErrorWords $stanza]); submitting our fields alone"
        } else {
            set form [::tacky::forms::parse $formNode]
        }
        set values {}
        foreach {var value} $fields {
            set field [expr {$form eq "" ? "" : [FormField $form $var]}]
            if {$field eq ""} {
                set form ""
            } elseif {$var eq "pubsub#max_items" && $value eq "max"
                    && [dict exists $field options] && [llength [dict get $field options]]} {
                set offered [lmap o [dict get $field options] { dict get $o value }]
                if {"max" ni $offered} {
                    set value $MaxItemsFallback
                    set numbers {}
                    foreach o $offered {
                        if {[string is entier -strict $o]} { lappend numbers $o }
                    }
                    if {[llength $numbers]} {
                        set value [lindex [lsort -integer -decreasing $numbers] 0]
                    }
                }
            }
            dict set values $var $value
        }
        $self Configure $node $item $fields $private $command $refusal $form $values 1
    }

    proc FormField {form var} {
        foreach f [dict get $form fields] {
            if {[dict get $f var] eq $var} { return $f }
        }
        return ""
    }

    method Configure {node item fields private command refusal form values firstTry} {
        if {$form ne ""} {
            set x [::tacky::forms::serialize [::tacky::forms::apply $form $values]]
        } else {
            set x [j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE -type hidden {
                    j value -body $NS#node_config
                }
                foreach {var value} $values {
                    j field -var $var { j value -body $value }
                }
            }]
        }
        $client iq request -type set -payload [j pubsub -ns $NS_OWNER {
            j configure -node $node { j #as-is $x }
        }] -command [mymethod OnConfigured $node $item $fields $private $command $refusal \
            $form $values $firstTry]
    }

    # Configured: publish again, with the options the node now has. A server
    # that would not take max_items=max is asked once more with a number;
    # one that refuses the configuration otherwise leaves a private item
    # unstored, and has an open one published without options.
    method OnConfigured {node item fields private command refusal form values firstTry stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            if {$firstTry && [dict exists $values pubsub#max_items]
                    && [dict get $values pubsub#max_items] eq "max"} {
                dict set values pubsub#max_items $MaxItemsFallback
                $self Configure $node $item $fields $private $command $refusal $form $values 0
                return
            }
            if {!$private && [AsksOpen $fields]} {
                jlog warn "pubsub: $node configuration refused\
                    ([ErrorWords $stanza]); publishing to the node as it is"
                $self SendPublish $node $item {} [list {*}$command]
                return
            }
            jlog warn "pubsub: $node configuration refused\
                ([ErrorWords $stanza]); not stored"
            if {$command ne ""} { {*}$command $refusal }
            return
        }
        set now {}
        foreach {var value} $fields {
            if {[dict exists $values $var]} { set value [dict get $values $var] }
            lappend now $var $value
        }
        $self SendPublish $node $item $now \
            [mymethod OnReconfiguredPublished $node $item $command]
    }

    # The publish after our own configure. MongooseIM's mod_pubsub_old
    # answers precondition-not-met to publish-options on any node that
    # already exists, the configuration it now has or not (node_call's
    # check_publish_options, defined for push nodes alone): there the node
    # is as $fields asked, since the server took our configuration a moment
    # ago, so the item goes out without options. Never before that. A
    # service without publish-options refusing them again is the same.
    method OnReconfiguredPublished {node item command stanza} {
        if {[IsPrecondition $stanza] || ([xsearch $stanza -get @type] eq "error"
                && [$self ownFeature $PUBLISH_OPTIONS] eq "unsupported")} {
            jlog inform "pubsub: $node refused publish-options again after its configuration; publishing to the node as configured"
            $self SendPublish $node $item {} [list {*}$command]
            return
        }
        if {$command ne ""} { {*}$command $stanza }
    }
}
