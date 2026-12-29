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
# never sees another node's items. Of one message from anyone but our own
# account the last MaxParts children are read, the state a node was left in
# among them: a service sends one, and every handler walks the whole stanza.
#
# A contact's node deleted, purged or emptied while we were signed out
# sends us no event, and the server's last-item push at our next initial
# presence has nothing to send for it: what a module kept from it would
# stay for good (0107-1 / 0108-1 on ejabberd: an
# activity text from a run before). A module that keeps the `current` item
# of a node in the store (pep_items) says so,
#     $client pubsub keeps $node
# and RecheckDelayMs after a fresh <Ready> (not an adopted stream's, whose
# pushes the call tier had) every publisher of a kept row from whom no
# event of that node came since is asked for the node's newest item; the
# answer reaches the handler as an event would (pubsub-tier checks
# included): the item as <items/>, an empty node as <purge/>, an
# item-not-found as <delete/>. Any other refusal leaves what is kept (since
# 1.2.10).
#
# An event for a session of before: a server that kept a lost session's
# stanzas for a resume hands them to the next session once it gives that one
# up (MongooseIM). They are addressed to the old full JID and say how a node
# was then, with no <delay/>: taken for news, one puts back a device its
# owner removed. Its content is never taken, of a node a module handles or
# one the host alone subscribed to. What else is done is the module's to
# say, by default nothing (its own nodes it reads whole at each <Ready>):
#     $client pubsub old $node ask    a node of one item, known by its events
#                                     alone: asked for once, when this
#                                     session has had no word of it from
#                                     that publisher (our own account or a
#                                     contact). Each node of `keeps` is one
#     $client pubsub old $node contacts   the same, a contact's alone: a node
#                                     its module reads whole on any event,
#                                     and our own at each <Ready>
#     $client pubsub old $node hand   the handler gets it all the same: it
#                                     reads the node itself (megolm), or an
#                                     item is news whenever it comes (a blog)
# These questions and those of `keeps` go out together, at most MaxAsked at
# a time.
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
#     $client pubsub ownAwaited           -> 1 while the answer is still to come
#     bus pubsub:<OwnInfo> -pep P -features {...}   when the answer lands
#                                            (-pep unknown -features {} for
#                                            an answer that says neither)
#
# Publishing (for the modules that write PEP; the answer stanza, or a
# synthesised error one, goes to $command as an `iq request -command` does):
#     $client pubsub publishItem $node $itemNode $fields $command ?$live?
#         An item with publish-options $fields ({var value ...}, "" for none).
#         Refused without a wire write once the server is known to lack PEP.
#         A precondition-not-met is recovered as below; a node asking
#         access_model open (OMEMO's keys, stickers) goes out without
#         options even when the server will not take our configuration.
#     $client pubsub publishPrivate $node $itemNode $fields $command ?$live?
#         XEP-0223 private storage: $fields must carry access_model whitelist
#         and persist_items. Refused once the server is known to lack PEP or
#         publish-options (§4: private data MUST NOT be stored then). Until
#         our disco#info has said publish-options it waits (Waiting): it
#         goes out once the answer names it, is refused when the answer
#         does not or no answer can be read (a timeout, an odd error; then
#         every later one this session is refused at once), so it is never
#         written to a server that may ignore the options (since 1.3.5). A
#         precondition-not-met (a node that exists with another
#         configuration, or a server that does not take max_items=max) is
#         recovered by configuring the node to $fields -- max_items falling
#         back to a number the server takes, our fields alone when the
#         node's form cannot be read -- and publishing again with the
#         configuration the node now has; bare only when that is refused
#         too, after the server took our configuration (MongooseIM refuses
#         publish-options on every existing node), never before, so the
#         node never goes out at the server's default access model.
#     Either asks max_items "max" only of a server whose disco#info names
#     pubsub#config-node-max (or has not answered yet), else the fallback
#     number: Openfire before OF-3416 never answers a request with "max"
#     (since 1.3.9). One with "max" left unanswered before that disco#info
#     is sent once more with the number.
#     Every publish of ours with publish-options goes through one of the
#     two (see "publishing" below). $live, a command prefix, is asked
#     before each step after the first (since 1.2.1): once it answers 0
#     the recovery goes no further and $command hears the answer of the
#     step it stopped after -- a module whose later write of the same item
#     supersedes this one, so this one's last publish cannot land after it.
#
# Encrypted items (XEP-0477 Pubsub Targeted Encryption, pte.tcl), for a
# module that keeps an item no one but its readers should see; internal,
# no host reaches them:
#     $client pubsub encryptItem $type $node $itemId $payload ?$target?
#         -> the <encrypted xmlns='urn:xmpp:pte:0'/> to publish as item
#         $itemId of $node in $payload's place. $type https://ns.another.im/sealed/1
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
# The generic client (since 1.2.0; the schema's pubsub module), on any
# service (-jid, our own PEP service when left out):
#     pubsub subscribe -jid S -node N              -> PubsubSubscription
#     pubsub unsubscribe -jid S -node N ?-subid I? -> ""
#     pubsub subscriptions -jid S ?-node N?        -> list of PubsubSubscription
#     pubsub create -jid S ?-node N? ?-config {var value ...}? -> the node
#     pubsub delete / purge -jid S -node N         -> ""
#     pubsub items -jid S -node N ?-max M? ?-before I? ?-after I? ?-ids L?
#                                                  -> PubsubItems
#     pubsub publish -jid S -node N -payload XML ?-id I? ?-options {..}?
#                                                  -> the item id
#     pubsub retract -jid S -node N -id I ?-notify 0|1?  -> ""
#     pubsub configuration -jid S -node N          -> DataForm
#     pubsub set_configuration -jid S -node N -values {var value ...} -> ""
#     pubsub affiliations -jid S -node N           -> list of {jid affiliation}
#     pubsub set_affiliations -jid S -node N -affiliations {jid aff ...} -> ""
#     bus/host pubsub <Notification> -jid S -node N -kind items|purge|delete|configuration
#                                    -items {PubsubItem ...} -retracted {id ...}
# The modules call the capitalised forms (Subscribe, Unsubscribe, Items,
# Publish, Retract, Create) with $command and $onerror, and name a kind
# for their subscriptions:
#     $client pubsub kind comments [mymethod OnComments]
# A notification for a node no handler is registered for is taken only
# from a (service, node) this account subscribed to, kept in the store
# (pubsub subscribed S N -> its kind, "" a host's, "-" none): to its kind's
# handler, else out to the host as <Notification>. Anything else is left
# to the dispatch chain as before (0). Several modules may follow the same
# node (a MUX room's space node is both mux's and spaces'): each kind is
# kept beside the others and handed every notification; ForgetKind drops
# one of them, Remember's "-" all.

tacky::type tacky_pubsub {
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
    # What a service that takes `max` for max_items names (XEP-0060 §16.4.4).
    # Openfire before OF-3416 (every release through 5.1.x, and 5.2.0 Alpha
    # builds of its main branch before 2026-10-20) names it not and never
    # answers a publish or configure that asks it: the iq is lost to a
    # NumberFormatException in its PEP handler.
    typevariable CONFIG_NODE_MAX http://jabber.org/protocol/pubsub#config-node-max

    variable client
    variable PubSubHandlers
    # node -> whose events it takes: any, own (-own-only), contacts,
    # allowed (-allowed, its command in Allowed).
    variable OwnOnly
    variable Allowed
    variable Pep unknown
    variable OwnFeatures {}
    variable OwnAwaited 0
    variable OwnKnown 0
    # 1 once our disco#info failed with nothing to read this session: what
    # it would have said stays unknown, and a private publish is refused.
    variable OwnUnsure 0
    # What the stream knew of our PEP service and roster when it dropped
    # (OnDisconnect), {Pep OwnFeatures RosterKnown}, "" when it knew
    # nothing: a resumed stream (XEP-0198) is the same session on the same
    # server, so it knows them again (OnResumed) without the disco#info a
    # fresh <Ready> asks.
    variable BeforeDrop ""
    # Private publishes made before our disco#info answered, oldest first:
    # id -> {node item fields command live timer} (publishPrivate), at most
    # MaxWaiting. Each waits as long as an iq made now would (the iq
    # layer's -default-timeout, its -offline-timeout without a stream),
    # then is refused, type wait (WaitedOut).
    variable Waiting {}
    variable WaitingSeq 0
    # Refusals not yet told (Refuse), id -> timer: dropped with the module,
    # whose callers go with it (the client's end refuses what waited).
    variable Refusals {}
    variable RefusalSeq 0
    typevariable MaxWaiting 256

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
    # How many children of the <event/>s of one message are read, from anyone
    # but our own account.
    typevariable MaxParts 16

    # The nodes whose kept rows are asked again after a fresh <Ready>
    # (keeps), node,publisher -> 1 for an event dispatched since, and the
    # pending timer.
    variable Kept {}
    variable Seen -array {}
    variable RecheckTimer ""
    typevariable RecheckDelayMs 30000
    # {node publisher} -> 0 while its question waits, 1 while it is out; and
    # node -> what its module wants of an event for a session of before.
    variable Asks {}
    # 1 while this session's kept rows are still to be asked (Recheck).
    variable KeptDue 0
    typevariable MaxAsked 8
    variable Old -array {}

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        array set PubSubHandlers {}
        array set OwnOnly {}
        array set Allowed {}
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        if {[$client kind] eq "client"} {
            set RosterKnown 0
            $client bus subscribe $self roster:<Changed> [mymethod OnRosterChanged]
            $client bus subscribe $self roster:<Unavailable> [mymethod OnRosterUnavailable]
        }
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {tacky::clock after cancel $RecheckTimer}
        dict for {id w} $Waiting { catch {tacky::clock after cancel [lindex $w 5]} }
        dict for {id t} $Refusals { catch {tacky::clock after cancel $t} }
    }

    # Whether $to is a full JID of ours that is not this session's.
    method ForSessionBefore {to} {
        set full [$client cget -jid]
        if {$to eq "" || $to eq $full || ![jid valid $to]} { return 0 }
        expr {[jid resource $to] ne "" && [jid resource $full] ne "" && [jid fromMe [jid bare $to] $full]
            && [jid norm $to] ne [jid norm $full]}
    }

    method OnMessage {stanza} {
        set parts {}
        set generic {}
        set others {}
        foreach child [dict get $stanza children] {
            if {[dict get $child tag] ne "event" || [dict get $child ns] ne $NS_EVENT} {
                lappend others $child
                continue
            }
            foreach sub [dict get $child children] {
                if {[dict get $sub tag] ni $EVENT_KINDS} continue
                set node [dict getdef $sub attrs node ""]
                if {$node eq ""} continue
                if {[info exists PubSubHandlers($node)]} {
                    lappend parts $node [dict replace $child children [list $sub]]
                } else {
                    lappend generic $node [dict replace $child children [list $sub]]
                }
            }
        }
        # A node no module handles is taken only from a service and node
        # this account subscribed to (the generic client below).
        if {[llength $generic]} {
            set gfrom [xsearch $stanza -get @from]
            if {$gfrom eq ""} { set gfrom [$client bare] }
            set taken {}
            if {[jid valid $gfrom] && [jid resource $gfrom] eq ""} {
                foreach {node event} $generic {
                    if {[$self subscribed $gfrom $node] ne "-"} { lappend taken $node $event }
                }
            }
            set generic $taken
        }
        if {[llength $parts] == 0 && [llength $generic] == 0} { return 0 }
        # A bounce (type error) carries back an event OUR service sent: the
        # node and items are ours, not the sender's, and would be filed as
        # its. MongooseIM bounces a notification to a resource gone
        # offline this way, from that full JID (service-unavailable).
        if {[xsearch $stanza -get @type] eq "error"} {
            jlog debug "Ignoring a bounced [lindex [concat $parts $generic] 0] event from\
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
            set from [$client bare]
            dict set stanza attrs from $from
        }
        set n [expr {([llength $parts] + [llength $generic]) / 2}]
        if {$n > $MaxParts && ![jid fromMe $from [$client cget -jid]]} {
            jlog warn "a message from '$from' with $n pubsub events: the last $MaxParts read"
            set parts [lrange $parts end-[expr {2 * $MaxParts - 1}] end]
            set generic [lrange $generic end-[expr {2 * $MaxParts - 1}] end]
        }
        foreach {node event} $parts {
            # The handler may have gone with an earlier part's work, and
            # OwnOnly with it.
            if {![info exists PubSubHandlers($node)]} continue
            set out [dict replace $stanza children [list {*}$others $event]]
            set refused [expr {($OwnOnly($node) eq "own" && ![jid fromMe $from [$client cget -jid]])
                || ($OwnOnly($node) in {contacts allowed} && ![$self Admits $node $from])}]
            # What the module will not read from $from is still the host's
            # where the host subscribed to that node there (pubsub subscribe).
            if {$refused && [$self subscribed $from $node] eq ""} {
                $self Generic $from $node $event $out
                continue
            }
            # A contact's own node comes to every resource advertising its
            # +notify (ours, for our own events): each contact's last item
            # on each sign-in, expected traffic, not an error.
            if {$OwnOnly($node) eq "own" && $refused} {
                jlog debug "Dropping $node event from '$from', not our own"
                continue
            }
            if {$refused} {
                if {!$RosterKnown && [llength $Held] < $MaxHeld} {
                    lappend Held [list $node $out]
                    continue
                }
                jlog inform "Dropping $node event from '$from', not a contact"
                continue
            }
            $self Hand $node $from $out
        }
        foreach {node event} $generic {
            set out [dict replace $stanza children [list {*}$others $event]]
            $self Generic $from $node $event $out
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
            $self Hand $node $from $out
        }
    }

    # An event let through, to its node's handler; one for a session of
    # before as its module wants it (old).
    method Hand {node from out} {
        set pub [jid norm [jid bare $from]]
        set old [expr {[info exists Old($node)] ? $Old($node) : ""}]
        if {$old ne "hand" && [$self ForSessionBefore [xsearch $out -get @to]]} {
            jlog debug "Passing over a $node event of '$from' for a session of before"
            if {$old in {ask contacts} && ![info exists Seen($node,$pub)] && [$self IsContact $from]
                    && !($old eq "contacts" && [jid fromMe $from [$client cget -jid]])
                    && ![dict exists $Asks [list $node $pub]]} {
                dict set Asks [list $node $pub] 0
                $self AskLater
            }
            return
        }
        set Seen($node,$pub) 1
        {*}$PubSubHandlers($node) $out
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

    method keeps {node} {
        if {$node ni $Kept} { lappend Kept $node }
        set Old($node) ask
    }

    method old {node what} { set Old($node) $what }

    method unhandler {node} {
        set Kept [lsearch -all -inline -exact -not $Kept $node]
        unset -nocomplain PubSubHandlers($node)
        unset -nocomplain OwnOnly($node)
        unset -nocomplain Allowed($node)
        unset -nocomplain Old($node)
    }

    # -- our own PEP service ------------------------------------------------

    method OnReady {args} {
        set BeforeDrop ""
        set Took {}
        set Pep unknown
        set OwnFeatures {}
        set OwnKnown 0
        set OwnUnsure 0
        set OwnAwaited 1
        ::tacky::disco::ask $client [jid bare [$client cget -jid]] [mymethod OnOwnInfo]
        $self StopRecheck
        set KeptDue [expr {[$client kind] eq "client" && [llength $Kept]
                && !([catch {$client readyAdopted} adopted] == 0 && $adopted)}]
        if {$KeptDue || [dict size $Asks]} { $self AskLater }
        if {[$client kind] eq "client"} {
            $self DropMlsNode
            # An OpenPGP key of ours still on PEP while OpenPGP is off here:
            # turned off while offline, or a 1.3 beta's (openpgp.tcl Leave).
            if {![$client has ox]} { catch {::tacky::xmpp::client::ox::Leave $client} }
        }
    }

    # The MLS key packages a 1.3 beta published (its PEP node
    # https://ns.another.im/mls/0; MLS is not in 1.3.0, parked for 2.0):
    # the node deleted once per account, so no peer keeps adding this
    # account to a group it can never read. Done once it is answered at
    # all (deleted, or never there), the mark in the store.
    method DropMlsNode {} {
        set acc [$client account_id]
        if {[catch {[$client store] module_get_text $acc pubsub mls_node_dropped} done] || $done ne ""} return
        $client iq request -type set -to [jid bare [$client cget -jid]] \
            -payload [j pubsub -ns $NS_OWNER { j delete -node https://ns.another.im/mls/0 }] \
            -command [mymethod MlsNodeDropped $acc]
    }

    method MlsNodeDropped {acc stanza} {
        if {[xsearch $stanza -get @type] ne "result"
                && [dict get [stanza_error $stanza] condition] ni {item-not-found feature-not-implemented forbidden}} return
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text $acc pubsub mls_node_dropped 1]]}
    }

    method StopRecheck {} {
        catch {tacky::clock after cancel $RecheckTimer}
        set RecheckTimer ""
        set KeptDue 0
        array unset Seen
        # What was out is asked again on the next stream.
        set Asks [dict map {key out} $Asks { string cat 0 }]
    }

    method AskLater {} {
        if {$RecheckTimer eq ""} {
            set RecheckTimer [tacky::clock after $RecheckDelayMs [mymethod Recheck]]
        }
    }

    # -- kept rows asked again (keeps) --------------------------------------

    method Recheck {} {
        set RecheckTimer ""
        if {$KeptDue} {
            set KeptDue 0
            foreach node $Kept {
                if {[catch {[$client store] pep_node_items [$client account_id] $node current} rows]} continue
                foreach {pub payload at} $rows {
                    if {![dict exists $Asks [list $node $pub]]} { dict set Asks [list $node $pub] 0 }
                }
            }
        }
        $self AskNext
    }

    # The questions waiting go out, MaxAsked at a time.
    method AskNext {} {
        set out [llength [lsearch -all -exact [dict values $Asks] 1]]
        dict for {key asked} $Asks {
            if {$out >= $MaxAsked} return
            if {$asked} continue
            lassign $key node pub
            if {[info exists Seen($node,$pub)] || ![info exists PubSubHandlers($node)]} {
                dict unset Asks $key
                continue
            }
            dict set Asks $key 1
            incr out
            $client iq request -type get -to $pub \
                -payload [j pubsub -ns $NS [list j items -node $node -max_items 1]] \
                -command [mymethod OnRechecked $node $pub]
        }
    }

    method OnRechecked {node pub stanza} {
        # 0 or gone: asked on a stream that ended.
        if {[dict getdef $Asks [list $node $pub] 0] != 1} return
        dict unset Asks [list $node $pub]
        try { $self Answered $node $pub $stanza } finally { $self AskNext }
    }

    method Answered {node pub stanza} {
        # An event that came while the question was out says it better.
        if {[info exists Seen($node,$pub)] || ![info exists PubSubHandlers($node)]} return
        if {[xsearch $stanza -get @type] eq "error"} {
            set condition [dict get [stanza_error $stanza] condition]
            if {$condition ne "item-not-found"} {
                jlog debug "pubsub $node: '$pub' kept, its node not readable ($condition)"
                return
            }
            set child [j delete -node $node]
        } else {
            set item [lindex [xsearch $stanza pubsub items item] end]
            if {$item eq ""} {
                set child [j purge -node $node]
            } else {
                set child [j items -node $node { j #as-is $item }]
            }
        }
        jlog debug "pubsub $node: '$pub' asked again after the sign-in"
        $self OnMessage [j message -from $pub {
            j event -ns $NS_EVENT { j #as-is $child }
        }]
    }

    method OnDisconnect {args} {
        $self StopRecheck
        if {$OwnKnown} {
            set BeforeDrop [list $Pep $OwnFeatures $RosterKnown]
        }
        set Pep unknown
        set OwnFeatures {}
        set OwnKnown 0
        set OwnUnsure 0
        set OwnAwaited 0
        if {[$client kind] eq "client"} {
            set RosterKnown 0
            set Held {}
        }
    }

    # The stream resumed (XEP-0198): what our disco#info said before the
    # drop holds again, and the private publishes made meanwhile go out.
    # Until 1.4.0-rc3 nothing was known after a resume (only a fresh
    # <Ready> asked), so every private publish of the session (a read
    # point, a bookmark) waited for an answer never asked for and was
    # refused a minute later. A drop before the answer came: asked now.
    method OnResumed {args} {
        if {[dict size $Asks]} { $self AskLater }
        if {$OwnKnown} return
        if {$BeforeDrop ne ""} {
            lassign $BeforeDrop pep features rosterKnown
            set BeforeDrop ""
            if {[$client kind] eq "client" && $rosterKnown} { $self ReleaseHeld }
            # The modules heard pubsub:<OwnInfo> at this session's start;
            # nothing in it changed, so it is not told again.
            $self SetOwn $pep $features
            return
        }
        set OwnUnsure 0
        set OwnAwaited 1
        ::tacky::disco::ask $client [jid bare [$client cget -jid]] [mymethod OnOwnInfo]
    }

    method OnOwnInfo {stanza} {
        set OwnAwaited 0
        if {[xsearch $stanza -get @type] ne "result"} {
            # Only an answer that says "nothing here" is a no; a timeout
            # leaves it unknown: an item is still published, a private one
            # is not (OwnUnsure, publishPrivate). The modules
            # waiting on the answer still hear that it came (-pep unknown):
            # bookmarks fetches its list then, from the store it last used.
            set condition [dict get [stanza_error $stanza] condition]
            if {$condition ni {feature-not-implemented service-unavailable item-not-found}} {
                set OwnUnsure 1
                $self FlushWaiting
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
            $self SetOwn [expr {$pep ? "supported" : "unsupported"}] $feats
            $client bus publish pubsub:<OwnInfo> -pep $Pep -features $OwnFeatures
            return
        }
        $self FlushWaiting
        $client bus publish pubsub:<OwnInfo> -pep $Pep -features $OwnFeatures
    }

    # What our disco#info said: $pep and $features known, and the private
    # publishes waiting for it decided (the suites set it with no answer).
    method SetOwn {pep features} {
        set Pep $pep
        set OwnFeatures [lsort -unique $features]
        set OwnKnown 1
        set OwnUnsure 0
        $self FlushWaiting
    }

    # A private publish waited as long as an iq would for our disco#info:
    # refused, type wait, so a caller that tries again later does.
    method WaitedOut {id} {
        if {![dict exists $Waiting $id]} return
        lassign [dict get $Waiting $id] node _ _ command
        dict unset Waiting $id
        jlog warn "pubsub: $node not published: the server's features did not come in time"
        $self Refuse $command remote-server-timeout \
            "Not known in time whether the server can keep a PEP node private (publish-options)" wait
    }

    # Our disco#info answered: the private publishes waiting for it go out
    # or are refused, as publishPrivate now decides.
    method FlushWaiting {} {
        set waiting $Waiting
        set Waiting {}
        dict for {id w} $waiting {
            lassign $w node item fields command live timer
            catch {tacky::clock after cancel $timer}
            if {$live ne "" && ![{*}$live]} {
                # Its caller still hears an answer, as a chain Stopped does.
                jlog inform "pubsub: $node private publish superseded while it waited"
                $self Refuse $command undefined-condition "Superseded before it was sent" wait
                continue
            }
            $self publishPrivate $node $item $fields $command $live
        }
    }

    method pep {} { return $Pep }

    # Every feature the account's disco#info named, sorted; {} before it
    # answered.
    method ownFeatures {} { return $OwnFeatures }
    method ownAwaited {} { return $OwnAwaited }

    method ownFeature {var} {
        if {!$OwnKnown} { return unknown }
        return [expr {$var in $OwnFeatures ? "supported" : "unsupported"}]
    }

    # -- encrypted items (XEP-0477) -----------------------------------------

    method encryptItem {mech node itemId payload {target ""}} {
        switch -- $mech {
            https://ns.another.im/sealed/1 {
                set enc [$client pte_seal sealFor "$node items" $node $itemId \
                    [tacky::clock microseconds] [::tacky::core::xml::write $payload]]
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
            https://ns.another.im/sealed/1 {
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
    #      (MongooseIM answers undefined-condition at times), a form
    #      without one of our fields, or a form the server refuses back
    #      (Openfire) gets a form of our fields alone, which a service
    #      merges with the node's configuration (§8.2.4);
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

    method publishItem {node item fields command {live ""}} {
        # An anonymous account publishes nothing to its PEP, whatever asks
        # (since 1.3.0-rc1): the server would keep it for the session. Its
        # OMEMO device list and bundle alone go (since the OM round,
        # 2026-11-28): a guest in a MUX channel, always encrypted, reads
        # and writes there only with them.
        if {![catch {$client anonymous} anon] && $anon && ![OmemoNode $node]} {
            $self Refuse $command not-allowed "An anonymous account publishes nothing"
            return
        }
        if {$Pep eq "unsupported"} {
            $self Refuse $command feature-not-implemented \
                "The server offers no PEP service"
            return
        }
        if {![llength $fields]} {
            $self SendPublish $node $item {} [list {*}$command]
            return
        }
        if {[$self PublishAsTook $node $item $fields 0 $command $live]} return
        set fields [$self MaxItemsFor $fields]
        $self SendPublish $node $item $fields \
            [mymethod OnOptionsPublished $node $item $fields 0 $command $live]
    }

    # $fields with max_items "max" made $MaxItemsFallback when our own
    # disco#info has named no config-node-max: such a server may never
    # answer the request at all (Openfire before OF-3416), so neither a
    # refusal nor the configure that follows one would ever come.
    method MaxItemsFor {fields} {
        if {[dict getdef $fields pubsub#max_items ""] ne "max"
                || [$self ownFeature $CONFIG_NODE_MAX] ne "unsupported"} {
            return $fields
        }
        jlog debug "pubsub: the server names no config-node-max; max_items $MaxItemsFallback for max"
        dict set fields pubsub#max_items $MaxItemsFallback
        return $fields
    }

    # Whether $node is one of OMEMO's public nodes (either profile's
    # device list or a bundle): what an anonymous account still publishes.
    proc OmemoNode {node} {
        expr {$node in {eu.siacs.conversations.axolotl.devicelist urn:xmpp:omemo:2:devices
                        urn:xmpp:omemo:2:bundles}
              || [string match eu.siacs.conversations.axolotl.bundles:* $node]}
    }

    method publishPrivate {node item fields command {live ""}} {
        # An anonymous account publishes nothing to its PEP, whatever asks
        # (since 1.3.0-rc1): the server would keep it for the session.
        if {![catch {$client anonymous} anon] && $anon} {
            $self Refuse $command not-allowed "An anonymous account publishes nothing"
            return
        }
        if {$Pep eq "unsupported"} {
            $self Refuse $command feature-not-implemented \
                "The server offers no PEP service"
            return
        }
        switch -- [$self ownFeature $PUBLISH_OPTIONS] {
            unsupported {
                jlog warn "pubsub: $node not published: the server names no publish-options,\
                    so it cannot keep the node private"
                $self Refuse $command feature-not-implemented \
                    "The server cannot keep a PEP node private (no publish-options)"
                return
            }
            unknown {
                # Not before our disco#info has said publish-options
                # (XEP-0223 §5): a server ignoring the options would keep
                # the item at its default access model (presence).
                if {$OwnUnsure} {
                    jlog warn "pubsub: $node not published: whether the server takes\
                        publish-options is not known (its disco#info did not answer)"
                    $self Refuse $command feature-not-implemented \
                        "Not known whether the server can keep a PEP node private (publish-options)" wait
                    return
                }
                if {[dict size $Waiting] >= $MaxWaiting} {
                    $self Refuse $command resource-constraint \
                        "Too many private publishes waiting for the server's features" wait
                    return
                }
                set id [incr WaitingSeq]
                set ms 60000
                catch {
                    set ms [$client iq cget [expr {[$client iq IsLive] ? "-default-timeout" : "-offline-timeout"}]]
                }
                set timer ""
                if {$ms > 0} { set timer [tacky::clock after $ms [mymethod WaitedOut $id]] }
                dict set Waiting $id [list $node $item $fields $command $live $timer]
                return
            }
        }
        if {[$self PublishAsTook $node $item $fields 1 $command $live]} return
        set fields [$self MaxItemsFor $fields]
        $self SendPublish $node $item $fields \
            [mymethod OnOptionsPublished $node $item $fields 1 $command $live]
    }

    # What a node took on this stream (OnReconfiguredPublished): node ->
    # {ASKED USED}, the options a publish asked and those the node took
    # after our configuration ({} for a bare publish, the service refusing
    # them again). A fresh stream forgets it (OnReady).
    variable Took {}

    # A publish asking $fields of a node that took other ones on this
    # stream goes as it did then: the options the node took, or bare where
    # the service refused them again after our configuration. Else every
    # publish ran the recovery anew, and every configuration it made went
    # to each of our devices as a configuration event (#104: Openfire's
    # max_items compare refused each XEP-0490 publish). 1 when it went.
    method PublishAsTook {node item fields private command live} {
        if {![dict exists $Took $node]} { return 0 }
        lassign [dict get $Took $node] asked used
        if {$asked ne $fields && $asked ne [$self MaxItemsFor $fields]} { return 0 }
        if {![llength $used]} {
            $self SendPublish $node $item {} [mymethod OnTookPublished $node $command]
        } else {
            $self SendPublish $node $item $used \
                [mymethod OnOptionsPublished $node $item $fields $private $command $live]
        }
        return 1
    }

    # A bare publish as the node took one: refused, forgotten, so the next
    # publish recovers from the start.
    method OnTookPublished {node command stanza} {
        if {[xsearch $stanza -get @type] eq "error"} { dict unset Took $node }
        if {$command ne ""} { {*}$command $stanza }
    }

    # The caller's $live said no more (a newer write of the item, or the
    # stream gone): the chain ends at the step just answered, and $command
    # hears that it was cut short, never that step's answer: a service's
    # refusal of the options (step 1) is no refusal of the item, and a
    # bookmark written as the app closed was taken back for it, the room
    # gone from every device (MongooseIM, where each write starts so).
    method Stopped {node live command} {
        if {$live eq "" || [{*}$live]} { return 0 }
        jlog inform "pubsub: $node publish superseded; its recovery goes no further"
        if {$command ne ""} { {*}$command [CutShort] }
        return 1
    }

    proc CutShort {} { ErrorStanza undefined-condition "The publish was cut short" wait }

    # A refusal answers after the caller's own call has returned, as an iq
    # answer would.
    method Refuse {command condition text {type cancel}} {
        if {$command eq ""} return
        set id [incr RefusalSeq]
        dict set Refusals $id [tacky::clock after idle [mymethod Refused $id $command \
            [ErrorStanza $condition $text $type]]]
    }

    method Refused {id command stanza} {
        dict unset Refusals $id
        {*}$command $stanza
    }

    proc ErrorStanza {condition text {type cancel}} {
        j iq -type error {
            j error -type $type {
                j $condition -ns $NS_STANZAS
                j text -ns $NS_STANZAS -body $text
            }
        }
    }

    method SendPublish {node item fields command} {
        $self SendPublishTo "" $node $item $fields $command
    }

    # The same to another service than our own PEP ( "" for ours).
    method SendPublishTo {to node item fields command} {
        set dest [expr {$to eq "" ? {} : [list -to $to]}]
        $client iq request -type set {*}$dest -command $command -payload [j pubsub -ns $NS {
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
    method OnOptionsPublished {node item fields private command live stanza} {
        # Asked with max_items "max" before our disco#info said whether the
        # server takes it, and no answer: once more with a number, unless
        # the server has since named config-node-max (MaxItemsFor).
        if {[dict getdef $fields pubsub#max_items ""] eq "max"
                && [xsearch $stanza -get @type] eq "error"
                && [dict get [stanza_error $stanza] condition] eq "remote-server-timeout"
                && [$self ownFeature $CONFIG_NODE_MAX] ne "supported"} {
            if {[$self Stopped $node $live $command]} return
            jlog inform "pubsub: $node publish with max_items max went unanswered;\
                again with max_items $MaxItemsFallback"
            dict set fields pubsub#max_items $MaxItemsFallback
            $self SendPublish $node $item $fields \
                [mymethod OnOptionsPublished $node $item $fields $private $command $live]
            return
        }
        set recover [IsPrecondition $stanza]
        if {!$recover && !$private && [xsearch $stanza -get @type] eq "error"
                && [$self ownFeature $PUBLISH_OPTIONS] eq "unsupported"} {
            set recover 1
        }
        if {!$recover} {
            if {$command ne ""} { {*}$command $stanza }
            return
        }
        if {[$self Stopped $node $live $command]} return
        jlog inform "pubsub: $node refused its publish-options; configuring the node"
        $client iq request -type get \
            -payload [j pubsub -ns $NS_OWNER { j configure -node $node }] \
            -command [mymethod OnConfigForm $node $item $fields $private $command $live $stanza]
    }

    # The node's form, with $fields put in. A max_items the form's options do
    # not offer becomes the largest it does, or the fallback number. No form,
    # or one lacking a field of ours: our fields alone ($form "").
    method OnConfigForm {node item fields private command live refusal stanza} {
        if {[$self Stopped $node $live $command]} return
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
            set field [if {$form ne ""} {FormField $form $var}]
            if {$field eq ""} {
                set form ""
            } elseif {$var eq "pubsub#max_items" && $value eq "max"
                    && [dict exists $field options] && [llength [dict get $field options]]} {
                set offered [lmap o [dict get $field options] { dict get $o value }]
                if {"max" ni $offered} {
                    set value $MaxItemsFallback
                    set numbers {}
                    foreach o $offered {
                        if {[::tacky::xmpp::isint $o]} { lappend numbers $o }
                    }
                    if {[llength $numbers]} {
                        set value [lindex [lsort -integer -decreasing $numbers] 0]
                    }
                }
            }
            dict set values $var $value
        }
        $self Configure $node $item $fields $private $command $live $refusal $form $values 1
    }

    proc FormField {form var} {
        foreach f [dict get $form fields] {
            if {[dict get $f var] eq $var} { return $f }
        }
        return ""
    }

    method Configure {node item fields private command live refusal form values firstTry} {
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
        }] -command [mymethod OnConfigured $node $item $fields $private $command $live \
            $refusal $form $values $firstTry]
    }

    # Configured: publish again, with the options the node now has. A server
    # that would not take max_items=max is asked once more with a number;
    # one that refuses the configuration otherwise leaves a private item
    # unstored, and has an open one published without options.
    method OnConfigured {node item fields private command live refusal form values firstTry stanza} {
        if {[$self Stopped $node $live $command]} return
        if {[xsearch $stanza -get @type] eq "error"} {
            if {$firstTry && [dict exists $values pubsub#max_items]
                    && [dict get $values pubsub#max_items] eq "max"} {
                dict set values pubsub#max_items $MaxItemsFallback
                $self Configure $node $item $fields $private $command $live $refusal $form $values 0
                return
            }
            # The node's own form refused back: our fields alone, which the
            # service merges (§8.2.4). Openfire 5.1 offers pubsub#collection
            # empty and refuses that very value (not-acceptable).
            if {$form ne ""} {
                jlog inform "pubsub: $node refused its own form back\
                    ([ErrorWords $stanza]); submitting our fields alone"
                $self Configure $node $item $fields $private $command $live $refusal "" $values 0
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
            # The account closed under the chain (iq failAll answered this
            # step): cut short, as in Stopped.
            if {$command ne ""} {
                {*}$command [if {[$client iq cget -refuse] ne ""} {CutShort} else {set refusal}]
            }
            return
        }
        set now {}
        foreach {var value} $fields {
            if {[dict exists $values $var]} { set value [dict get $values $var] }
            lappend now $var $value
        }
        $self SendPublish $node $item $now \
            [mymethod OnReconfiguredPublished $node $item $command $live $fields $now]
    }

    # The publish after our own configure. MongooseIM's mod_pubsub_old
    # answers precondition-not-met to publish-options on any node that
    # already exists, the configuration it now has or not (node_call's
    # check_publish_options, defined for push nodes alone): there the node
    # is as $fields asked, since the server took our configuration a moment
    # ago, so the item goes out without options. Never before that. A
    # service without publish-options refusing them again is the same.
    # Either way, what the node took is what its next publish on this
    # stream carries (PublishAsTook).
    method OnReconfiguredPublished {node item command live asked now stanza} {
        if {[IsPrecondition $stanza] || ([xsearch $stanza -get @type] eq "error"
                && [$self ownFeature $PUBLISH_OPTIONS] eq "unsupported")} {
            if {[$self Stopped $node $live $command]} return
            jlog inform "pubsub: $node refused publish-options again after its configuration; publishing to the node as configured"
            $self SendPublish $node $item {} [mymethod OnBarePublished $node $asked $command]
            return
        }
        if {[xsearch $stanza -get @type] eq "result"} { dict set Took $node [list $asked $now] }
        if {$command ne ""} { {*}$command $stanza }
    }

    method OnBarePublished {node asked command stanza} {
        if {[xsearch $stanza -get @type] eq "result"} { dict set Took $node [list $asked {}] }
        if {$command ne ""} { {*}$command $stanza }
    }

    # -- the generic client (XEP-0060 §6-§8, since 1.2.0) --------------------
    #
    # The host's verbs (the schema's pubsub module) and the same requests for
    # the modules (microblog), on any service: -jid names it, our
    # own bare JID (our PEP service) when left out. Each answers -command
    # with its reply or -onerror with the service's refusal in words.
    #
    # Subscriptions we make are kept in the store (module pubsub, key
    # subscriptions: {service node kind} each), so a notification for a node
    # no module registered a handler for is taken only from a service and
    # node this account subscribed to, never from anyone who sends one: it
    # goes to the handler of its kind (`$client pubsub kind K CMD`, a module
    # following feeds, comments or attachments) or, for a host's own
    # subscription (kind ""), out as pubsub <Notification>.

    typevariable SUBS_KEY subscriptions
    typevariable MaxSubscriptions 4096
    # The largest payload `publish` takes from a host, as XML text.
    typevariable MaxPayloadBytes 262144
    variable Subs {}
    variable SubsLoaded 0
    variable KindHandlers {}

    # A host's -jid, or our own bare JID; refused when it is not a JID.
    method ServiceOf {who args} {
        set service [string trim [dict getdef $args -jid ""]]
        if {$service eq ""} { return [$client bare] }
        if {![jid valid $service] || [jid resource $service] ne ""} {
            error "pubsub $who: not a bare JID: \"$service\""
        }
        return [jid norm $service]
    }

    proc NodeArg {who args} {
        set node [dict getdef $args -node ""]
        if {$node eq ""} { error "pubsub $who: -node is required" }
        return $node
    }

    proc Done {command value} {
        if {$command ne ""} { {*}$command $value }
    }

    proc Failed {onerror msg} {
        if {$onerror ne ""} {
            {*}$onerror $msg
        } else {
            jlog warn "pubsub: $msg"
        }
    }

    # An iq to $service; a result goes through $onok (a command prefix
    # taking the stanza and answering the reply), an error to $onerror as
    # "$what: <the service's words>".
    method Ask {iqType service payload what onok command onerror} {
        $client iq request -type $iqType -to $service -payload $payload \
            -command [mymethod OnAsked $what $onok $command $onerror]
    }

    method OnAsked {what onok command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            Failed $onerror "$what: [stanza_error_text $stanza]"
            return
        }
        if {[catch {{*}$onok $stanza} value]} {
            Failed $onerror "$what: $value"
            return
        }
        Done $command $value
    }

    proc Nothing {stanza} { return "" }

    # A jabber:x:data submit of FORM_TYPE $formType with {var value ...},
    # a list value for a field of several.
    proc SubmitForm {formType values} {
        j x -ns jabber:x:data -type submit {
            j field -var FORM_TYPE -type hidden { j value -body $formType }
            foreach {var value} $values {
                j field -var $var { j value -body $value }
            }
        }
    }

    # -- the subscriptions this account holds --------------------------------

    # Subs: {service node} -> the kinds kept for it, each a module's (a
    # word, or a list whose first word names it) or a host's "" (alone:
    # a module's kind takes its place). The store keeps one {service node
    # kind} per kind.
    method LoadSubs {} {
        if {$SubsLoaded} return
        set SubsLoaded 1
        set Subs {}
        if {[catch {[$client store] module_get_text [$client account_id] pubsub $SUBS_KEY} text]
                || [catch {llength $text}]} {
            return
        }
        foreach entry $text {
            if {[llength $entry] != 3} continue
            lassign $entry service node kind
            set key [list $service $node]
            dict set Subs $key [AddKind [dict getdef $Subs $key {}] $kind]
        }
    }

    method SaveSubs {} {
        set text [list]
        dict for {key kinds} $Subs {
            foreach kind $kinds { lappend text [list {*}$key $kind] }
        }
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] pubsub $SUBS_KEY $text]]}
    }

    # KINDS with KIND kept: a module's replaces the host's "" and its own
    # earlier one (by its first word); a host's "" is kept only alone.
    proc AddKind {kinds kind} {
        if {$kind eq ""} {
            return [expr {[llength $kinds] ? $kinds : [list ""]}]
        }
        set out [lmap k $kinds {
            expr {$k eq "" || [lindex $k 0] eq [lindex $kind 0] ? [continue] : $k}
        }]
        lappend out $kind
        return $out
    }

    # Keep (or forget, $kind "-", every kind of it) a subscription to
    # $node on $service. A module's kind wins over a host's "" for the
    # same node; another module's stays beside it.
    method Remember {service node kind} {
        $self LoadSubs
        set key [list [jid norm $service] $node]
        if {$kind eq "-"} {
            if {![dict exists $Subs $key]} return
            dict unset Subs $key
        } else {
            set before [dict getdef $Subs $key {}]
            set after [AddKind $before $kind]
            if {$after eq $before} return
            if {![dict exists $Subs $key] && [dict size $Subs] >= $MaxSubscriptions} {
                jlog warn "pubsub: $MaxSubscriptions subscriptions kept already; $node on $service is not"
                return
            }
            dict set Subs $key $after
        }
        $self SaveSubs
    }

    # Drop one module's kind of the subscription to $node on $service (by
    # its first word; "" the host's), the others kept; the subscription
    # is forgotten with its last kind.
    method ForgetKind {service node kind} {
        $self LoadSubs
        set key [list [jid norm $service] $node]
        if {![dict exists $Subs $key]} return
        set name [lindex $kind 0]
        set before [dict get $Subs $key]
        set after [lmap k $before { expr {[lindex $k 0] eq $name ? [continue] : $k} }]
        if {$after eq $before} return
        if {[llength $after]} { dict set Subs $key $after } else { dict unset Subs $key }
        $self SaveSubs
    }

    # The kind of our subscription to $node on $service: "" for a host's,
    # a module's own word (the first kept, when several modules follow
    # it), or "-" when we hold none.
    method subscribed {service node} {
        $self LoadSubs
        set key [list [jid norm $service] $node]
        if {![dict exists $Subs $key]} { return - }
        return [lindex [dict get $Subs $key] 0]
    }

    # Every kind kept for $node on $service ({} for none).
    method subscribedKinds {service node} {
        $self LoadSubs
        dict getdef $Subs [list [jid norm $service] $node] {}
    }

    # Every {service node kind} kept, for one kind (its first word) or all.
    method subscriptionsKept {{kind *}} {
        $self LoadSubs
        set out {}
        dict for {key kinds} $Subs {
            foreach k $kinds {
                if {$kind ne "*" && $k ne $kind && [lindex $k 0] ne $kind} continue
                lappend out [list {*}$key $k]
            }
        }
        return $out
    }

    # kind $kind $command: a module takes the notifications of its kind's
    # subscriptions ({*}$command $stanza, from filled in), a kept kind's
    # first word naming it; "" drops it.
    method kind {kind command} {
        if {$command eq ""} {
            dict unset KindHandlers $kind
        } else {
            dict set KindHandlers $kind $command
        }
    }

    # A notification's part for an unhandled node: to its kind's handler,
    # or out to the host. 1 when it was ours to take.
    method Generic {from node event stanza} {
        set kinds [$self subscribedKinds $from $node]
        if {![llength $kinds]} { return 0 }
        if {$kinds eq [list ""] && [$self ForSessionBefore [xsearch $stanza -get @to]]} { return 1 }
        set sub [lindex [dict get $event children] 0]
        set what [dict get $sub tag]
        # A node deleted takes our subscription with it (§8.4.2).
        if {$what eq "delete"} { $self Remember $from $node - }
        # A kind is a word, or a list whose first word names the handler
        # (a module keeping what the subscription is about beside it);
        # every module following the node hears of it.
        set handled 0
        foreach kind $kinds {
            if {$kind ne "" && [dict exists $KindHandlers [lindex $kind 0]]} {
                {*}[dict get $KindHandlers [lindex $kind 0]] $stanza
                set handled 1
            }
        }
        if {$handled} { return 1 }
        set items {}
        set retracted {}
        if {$what eq "items"} {
            foreach i [dict get $sub children] {
                switch -- [dict get $i tag] {
                    item { lappend items [ItemView $i] }
                    retract {
                        set id [xsearch $i -get @id]
                        if {$id ne ""} { lappend retracted $id }
                    }
                }
            }
        }
        $client emit pubsub <Notification> -jid $from -node $node -kind $what \
            -items $items -retracted $retracted
        return 1
    }

    # A PubsubItem of an <item/>: its id, publisher and payload as XML.
    proc ItemView {item} {
        set payload ""
        foreach c [dict get $item children] {
            set payload [::tacky::core::xml::write $c]
            break
        }
        dict create id [xsearch $item -get @id] \
            publisher [xsearch $item -get @publisher] payload $payload
    }

    # -- the host's verbs ------------------------------------------------------

    # subscribe -jid S -node N  -> PubsubSubscription
    method subscribe {args} {
        set service [$self ServiceOf subscribe {*}$args]
        set node [NodeArg subscribe {*}$args]
        $self Subscribe $service $node "" \
            [dict getdef $args -command ""] [tacky_onerror $client pubsub subscribe \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    # For the modules too: subscribe our bare JID, kept as $kind once the
    # service says subscribed or pending.
    method Subscribe {service node kind command onerror} {
        set me [$client bare]
        $self Ask set $service [j pubsub -ns $NS { j subscribe -node $node -jid $me }] \
            "Could not subscribe to $node on $service" \
            [mymethod Subscribed $service $node $kind] $command $onerror
    }

    method Subscribed {service node kind stanza} {
        set sub [lindex [xsearch $stanza pubsub subscription] 0]
        # XEP-0060 §6.1.4: an empty result is a subscription made.
        set state subscribed
        set subid ""
        if {$sub ne ""} {
            set state [xsearch $sub -get @subscription]
            if {$state eq ""} { set state subscribed }
            set subid [xsearch $sub -get @subid]
        }
        if {$state in {subscribed pending unconfigured}} {
            $self Remember $service $node $kind
        }
        dict create jid $service node $node subid $subid state $state
    }

    # unsubscribe -jid S -node N ?-subid I?  -> ""
    method unsubscribe {args} {
        set service [$self ServiceOf unsubscribe {*}$args]
        set node [NodeArg unsubscribe {*}$args]
        $self Unsubscribe $service $node [dict getdef $args -subid ""] \
            [dict getdef $args -command ""] [tacky_onerror $client pubsub unsubscribe \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    method Unsubscribe {service node subid command onerror} {
        set me [$client bare]
        set attrs [list -node $node -jid $me]
        if {$subid ne ""} { lappend attrs -subid $subid }
        $client iq request -type set -to $service \
            -payload [j pubsub -ns $NS { j unsubscribe {*}$attrs }] \
            -command [mymethod OnUnsubscribed $service $node $command $onerror]
    }

    method OnUnsubscribed {service node command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            # Not subscribed, or no such node: there is nothing to hold.
            set gone [expr {[llength [xsearch $stanza error not-subscribed -ns $NS_ERRORS]]
                || [dict get [stanza_error $stanza] condition] eq "item-not-found"}]
            if {!$gone} {
                Failed $onerror "Could not unsubscribe from $node on $service: [stanza_error_text $stanza]"
                return
            }
        }
        $self Remember $service $node -
        Done $command ""
    }

    # subscriptions -jid S ?-node N?  -> list of PubsubSubscription, ours
    method subscriptions {args} {
        set service [$self ServiceOf subscriptions {*}$args]
        set node [dict getdef $args -node ""]
        set attrs [expr {$node eq "" ? {} : [list -node $node]}]
        $self Ask get $service [j pubsub -ns $NS { j subscriptions {*}$attrs }] \
            "Could not list the subscriptions on $service" \
            [mymethod OnSubscriptions $service $node] \
            [dict getdef $args -command ""] [tacky_onerror $client pubsub subscriptions \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    method OnSubscriptions {service only stanza} {
        set me [$client bare]
        set out {}
        set held {}
        foreach s [xsearch $stanza pubsub subscriptions subscription] {
            set who [xsearch $s -get @jid]
            if {$who ne "" && [jid norm [jid bare $who]] ne $me} continue
            set node [xsearch $s -get @node]
            if {$node eq ""} { set node $only }
            if {$node eq ""} continue
            set state [xsearch $s -get @subscription]
            if {$state eq ""} { set state subscribed }
            lappend out [dict create jid $service node $node \
                subid [xsearch $s -get @subid] state $state]
            if {$state in {subscribed pending unconfigured}} { lappend held $node }
        }
        # What the service says is what we hold there: one we kept that it
        # no longer lists is gone; one it lists we did not keep is the host's.
        $self LoadSubs
        set changed 0
        dict for {key kind} $Subs {
            lassign $key s n
            if {$s ne $service || ($only ne "" && $n ne $only)} continue
            if {$n ni $held} { dict unset Subs $key; set changed 1 }
        }
        foreach n $held {
            if {![dict exists $Subs [list $service $n]]} {
                dict set Subs [list $service $n] [list ""]
                set changed 1
            }
        }
        if {$changed} { $self SaveSubs }
        return $out
    }

    # create -jid S ?-node N? ?-config {var value ...}?  -> the node's name
    method create {args} {
        set service [$self ServiceOf create {*}$args]
        $self Create $service [dict getdef $args -node ""] [dict getdef $args -config {}] \
            [dict getdef $args -command ""] [tacky_onerror $client pubsub create \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    method Create {service node config command onerror} {
        set attrs [expr {$node eq "" ? {} : [list -node $node]}]
        set payload [j pubsub -ns $NS {
            j create {*}$attrs
            if {[dict size $config]} {
                j configure { j #as-is [SubmitForm $NS#node_config $config] }
            }
        }]
        $self Ask set $service $payload "Could not create [if {$node eq ""} {string cat "a node"} else {string cat $node}] on $service" \
            [list apply {{node stanza} {
                set made [xsearch $stanza pubsub create -get @node]
                if {$made eq ""} {string cat $node} else {string cat $made}
            }} $node] $command $onerror
    }

    # delete -jid S -node N  -> ""
    method delete {args} {
        set service [$self ServiceOf delete {*}$args]
        set node [NodeArg delete {*}$args]
        $self Ask set $service [j pubsub -ns $NS_OWNER { j delete -node $node }] \
            "Could not delete $node on $service" [mymethod Deleted $service $node] \
            [dict getdef $args -command ""] [tacky_onerror $client pubsub delete \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    method Deleted {service node stanza} {
        $self Remember $service $node -
        return ""
    }

    # purge -jid S -node N  -> ""
    method purge {args} {
        set service [$self ServiceOf purge {*}$args]
        set node [NodeArg purge {*}$args]
        $self Ask set $service [j pubsub -ns $NS_OWNER { j purge -node $node }] \
            "Could not purge $node on $service" [list Nothing] \
            [dict getdef $args -command ""] [tacky_onerror $client pubsub purge \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    # items -jid S -node N ?-max M? ?-before I? ?-after I? ?-ids {I ...}?
    #   -> {items {PubsubItem ...} first F last L count C}
    method items {args} {
        set service [$self ServiceOf items {*}$args]
        set node [NodeArg items {*}$args]
        set page {}
        foreach k {max before after} {
            if {[dict exists $args -$k]} { dict set page $k [dict get $args -$k] }
        }
        $self Items $service $node $page [dict getdef $args -ids {}] \
            [dict getdef $args -command ""] [tacky_onerror $client pubsub items \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    # For the modules too. $page {max M before B after A ?rsm 1?}: with
    # before or after, or rsm 1 (since 1.3.0, microblog posts_page: the
    # first page as RSM's), an RSM page (XEP-0059, §6.5.4); with max alone,
    # max_items (the newest M, §6.5.7).
    method Items {service node page ids command onerror} {
        set max [dict getdef $page max ""]
        if {$max ne "" && ![string is entier -strict $max]} {
            Failed $onerror "pubsub items: -max is not a number: \"$max\""
            return
        }
        set rsm [expr {[dict exists $page before] || [dict exists $page after]
            || [dict getdef $page rsm 0]}]
        set attrs [list -node $node]
        if {$max ne "" && !$rsm && ![llength $ids]} { lappend attrs -max_items $max }
        set payload [j pubsub -ns $NS {
            j items {*}$attrs {
                foreach id $ids { j item -id $id }
            }
            if {$rsm} {
                set r {}
                if {$max ne ""} { lappend r -max $max }
                foreach k {before after} {
                    if {[dict exists $page $k]} { lappend r -$k [dict get $page $k] }
                }
                j #as-is [::tacky::rsm::request {*}$r]
            }
        }]
        $self Ask get $service $payload "Could not read $node on $service" \
            [list apply {{stanza} {
                set pubsub [lindex [xsearch $stanza pubsub] 0]
                set items [lmap i [xsearch $stanza pubsub items item] {
                    ::tacky_pubsub::ItemView $i
                }]
                set rsm [expr {$pubsub eq "" ? {} : [::tacky::rsm::parse $pubsub]}]
                dict create items $items \
                    first [dict getdef $rsm first ""] last [dict getdef $rsm last ""] \
                    count [dict getdef $rsm count ""]
            }}] $command $onerror
    }

    # publish -jid S -node N -payload XML ?-id I? ?-options {var value ...}?
    #   -> the item's id
    method publish {args} {
        set service [$self ServiceOf publish {*}$args]
        set node [NodeArg publish {*}$args]
        set xml [dict getdef $args -payload ""]
        if {[string length $xml] > $MaxPayloadBytes} {
            error "pubsub publish: the payload is over $MaxPayloadBytes bytes"
        }
        if {[catch {::tacky::core::xml::parse [string trim $xml]} payload]} {
            error "pubsub publish: the payload is not one XML element: $payload"
        }
        set id [dict getdef $args -id ""]
        $self Publish $service $node $id $payload [dict getdef $args -options {}] \
            [dict getdef $args -command ""] [tacky_onerror $client pubsub publish \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    # For the modules too: our own PEP service through publishItem (its
    # publish-options recovery), any other plainly.
    method Publish {service node id payload pubOptions command onerror} {
        set attrs [expr {$id eq "" ? {} : [list -id $id]}]
        set item [j item {*}$attrs { j #as-is $payload }]
        set then [mymethod OnPublished $service $node $id $command $onerror]
        if {[jid norm $service] eq [$client bare]} {
            $self publishItem $node $item $pubOptions $then
        } else {
            $self SendPublishTo $service $node $item $pubOptions $then
        }
    }

    method OnPublished {service node id command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            Failed $onerror "Could not publish to $node on $service: [stanza_error_text $stanza]"
            return
        }
        set given [xsearch $stanza pubsub publish item -get @id]
        # Not expr's ?:, which answers a number-looking id as a number
        # (0x10 as 16, 70262E937439 as Inf).
        Done $command [if {$given ne ""} {string cat $given} else {string cat $id}]
    }

    # retract -jid S -node N -id I ?-notify 0|1?  -> ""
    method retract {args} {
        set service [$self ServiceOf retract {*}$args]
        set node [NodeArg retract {*}$args]
        set id [dict getdef $args -id ""]
        if {$id eq ""} { error "pubsub retract: -id is required" }
        set notify [expr {[dict getdef $args -notify 1] ? "true" : "false"}]
        $self Retract $service $node $id $notify \
            [dict getdef $args -command ""] [tacky_onerror $client pubsub retract \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    method Retract {service node id notify command onerror} {
        $self Ask set $service [j pubsub -ns $NS {
            j retract -node $node -notify $notify { j item -id $id }
        }] "Could not retract $id from $node on $service" [list Nothing] $command $onerror
    }

    # configuration -jid S -node N  -> the node's configuration form
    method configuration {args} {
        set service [$self ServiceOf configuration {*}$args]
        set node [NodeArg configuration {*}$args]
        $self Ask get $service [j pubsub -ns $NS_OWNER { j configure -node $node }] \
            "Could not read the configuration of $node on $service" \
            [list apply {{stanza} {
                set x [xsearch $stanza pubsub configure x -ns jabber:x:data -get node]
                if {$x eq ""} { error "the answer holds no form" }
                ::tacky::forms::parse $x
            }}] [dict getdef $args -command ""] [tacky_onerror $client pubsub configuration \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    # set_configuration -jid S -node N -values {var value ...}  -> ""
    # The node's form is read, filled with -values and sent back; a field
    # the form lacks is sent as given (the service merges, §8.2.4). A
    # service that refuses its own form back (Openfire 5.1: the empty
    # pubsub#collection it offers is not-acceptable) is asked once more
    # with -values alone, as the publish path's Configure does.
    method set_configuration {args} {
        set service [$self ServiceOf set_configuration {*}$args]
        set node [NodeArg set_configuration {*}$args]
        set values [dict getdef $args -values {}]
        set command [dict getdef $args -command ""]
        set onerror [tacky_onerror $client pubsub set_configuration \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $client iq request -type get -to $service \
            -payload [j pubsub -ns $NS_OWNER { j configure -node $node }] \
            -command [mymethod OnNodeForm $service $node $values $command $onerror]
    }

    method OnNodeForm {service node values command onerror stanza} {
        set x [xsearch $stanza pubsub configure x -ns jabber:x:data -get node]
        if {[xsearch $stanza -get @type] ne "result" || $x eq ""} {
            Failed $onerror "Could not read the configuration of $node on $service: [stanza_error_text $stanza]"
            return
        }
        set form [::tacky::forms::parse $x]
        set known [lmap f [dict get $form fields] { dict get $f var }]
        set extra {}
        foreach {var value} $values {
            if {$var ni $known} { lappend extra $var $value }
        }
        set sub [::tacky::forms::serialize [::tacky::forms::apply $form $values]]
        foreach {var value} $extra {
            dict lappend sub children [j field -var $var { j value -body $value }]
        }
        $client iq request -type set -to $service \
            -payload [j pubsub -ns $NS_OWNER { j configure -node $node { j #as-is $sub } }] \
            -command [mymethod OnNodeFormSent $service $node $values $command $onerror]
    }

    method OnNodeFormSent {service node values command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"
                && [dict get [stanza_error $stanza] condition] in {not-acceptable bad-request}} {
            jlog inform "pubsub: $node refused its own form back\
                ([ErrorWords $stanza]); submitting our fields alone"
            $self Ask set $service [j pubsub -ns $NS_OWNER {
                j configure -node $node { j #as-is [SubmitForm $NS#node_config $values] }
            }] "Could not configure $node on $service" [list Nothing] $command $onerror
            return
        }
        $self OnAsked "Could not configure $node on $service" [list Nothing] $command $onerror $stanza
    }

    # affiliations -jid S -node N  -> list of {jid affiliation}
    method affiliations {args} {
        set service [$self ServiceOf affiliations {*}$args]
        set node [NodeArg affiliations {*}$args]
        $self Ask get $service [j pubsub -ns $NS_OWNER { j affiliations -node $node }] \
            "Could not read the affiliations of $node on $service" \
            [list apply {{stanza} {
                lmap a [xsearch $stanza pubsub affiliations affiliation] {
                    dict create jid [xsearch $a -get @jid] affiliation [xsearch $a -get @affiliation]
                }
            }}] [dict getdef $args -command ""] [tacky_onerror $client pubsub affiliations \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    typevariable AFFILIATIONS {owner publisher publish-only member none outcast}

    # set_affiliations -jid S -node N -affiliations {jid affiliation ...}  -> ""
    method set_affiliations {args} {
        set service [$self ServiceOf set_affiliations {*}$args]
        set node [NodeArg set_affiliations {*}$args]
        set affs [dict getdef $args -affiliations {}]
        if {[catch {dict size $affs}] || ![dict size $affs]} {
            error "pubsub set_affiliations: -affiliations is an object of JID to affiliation"
        }
        dict for {who aff} $affs {
            if {![jid valid $who]} { error "pubsub set_affiliations: not a JID: \"$who\"" }
            if {$aff ni $AFFILIATIONS} {
                error "pubsub set_affiliations: \"$aff\" is not one of [join $AFFILIATIONS {, }]"
            }
        }
        $self Ask set $service [j pubsub -ns $NS_OWNER {
            j affiliations -node $node {
                dict for {who aff} $affs { j affiliation -jid $who -affiliation $aff }
            }
        }] "Could not set the affiliations of $node on $service" [list Nothing] \
            [dict getdef $args -command ""] [tacky_onerror $client pubsub set_affiliations \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }
}
