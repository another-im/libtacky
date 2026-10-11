# tacky_autofetchsync - the PEP sync behind the autofetch module
# (autofetch.tcl), one per account: the installation's list of hosts whose
# files are fetched without asking, synced to the user's other devices
# through this account's private node
#
#   urn:tacky:autofetch:0   no XEP carries such a list, so the namespace is
#       ours (ROBOTS.md 7). One item, id `current`, the whole list each
#       time, as a XEP-0477 (PTE) item under our mechanism
#       urn:tacky:sealed:1, the envelope chatsync.tcl's header describes,
#       with the list's XML (autofetch.tcl Serialize) as the plaintext and
#       {urn:tacky:autofetch:0 current} as its context. Sealed to the
#       account's own devices OMEMO trusts and signed by the publishing
#       device's identity (chatsync sealFor), opened only when `by` is this
#       account and the signature verifies under a device of ours
#       (pteEnvelope, openSealed): the server, which holds the node, can
#       neither read the list nor plant a host in it, and so cannot make a
#       device fetch from a host the user never chose. An item that is not
#       sealed is refused. The stamp is the list's own (autofetch.tcl Ts),
#       so every account's item carries the same one for the same list.
#
# The node is read once on <Ready>; a newer item than the list here is
# applied (autofetch applyRemote, which passes it on to the other accounts'
# nodes), an older or equal one is ignored, and when the node holds nothing
# or something older the list here is published to it. A PEP event does the
# same while the session is up. The list is published again whenever it
# changes here (autofetch Publish -> publish), once the session is ready; a
# change made while it is not waits for the next <Ready>, whose read then
# finds the node older and publishes. A device without an OMEMO identity
# publishes nothing (chatsync says so once), and a server without PEP or
# publish-options is told of once a connection, as for the tags.
#
# No verbs: `autofetch` is the face hosts call.

snit::type tacky_autofetchsync {
    option -client -readonly yes

    typevariable NS urn:tacky:autofetch:0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable ITEM current
    # XEP-0223: whitelist, persistent, one item.
    typevariable PRIVATE {
        pubsub#persist_items true pubsub#max_items 1
        pubsub#send_last_published_item never pubsub#access_model whitelist
    }

    variable client
    # The backend whose autofetch module this syncs for, reached as
    # `$Backend autofetch`; "" when the client has no backend (a bare test
    # client): nothing is synced then.
    variable Backend ""
    # 1 while the session is up and the node has been asked for.
    variable Ready 0
    # 1 once this connection logged that the server keeps nothing private.
    variable NoPepLogged 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set backend [$client cget -owner]
        if {[info commands $backend] ne "" && ![catch {$backend autofetch attach $self}]} {
            set Backend $backend
        }
        $client pubsub handler $NS -own-only [mymethod OnEvent]
        $client caps addFeature $NS+notify
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self <Interrupted> [mymethod OnDown]
        $client bus subscribe $self omemo:<IdentityReady> [mymethod OnIdentity]
    }

    destructor {
        catch {$Backend autofetch detach $self}
        catch {$client pubsub unhandler $NS}
        catch {$client bus unsubscribe $self}
    }

    # -- the session --------------------------------------------------------

    method OnReady {args} {
        set NoPepLogged 0
        set Ready 0
        if {$Backend eq ""} return
        $client iq request -type get -payload [j pubsub -ns $NS_PUBSUB {
            j items -node $NS
        }] -command [mymethod OnResult]
    }

    # A resumed stream kept the node's events; the list here is what it was.
    method OnResumed {args} {
        set Ready 1
    }

    method OnDown {args} {
        set Ready 0
    }

    # An identity made after the read: the list could not be sealed then.
    method OnIdentity {args} {
        if {$Ready && $Backend ne "" && [$Backend autofetch ts] > 0} { $self publish }
    }

    # The node as read: the item applied when newer; ours published when the
    # node holds nothing, something older, or nothing readable.
    method OnResult {stanza} {
        set Ready 1
        set newest 0
        if {[xsearch $stanza -get @type] ne "error"} {
            xsearch $stanza pubsub items item -script itemNode {
                set ts [$self Apply $itemNode]
                if {$ts > $newest} { set newest $ts }
            }
        }
        set ts [$Backend autofetch ts]
        if {$ts > $newest && $ts > 0} { $self publish }
    }

    method OnEvent {stanza} {
        set eventNodes [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event]
        if {[llength $eventNodes] == 0 || $Backend eq ""} return
        # A purged or deleted node holds no list; ours stays and goes back
        # up with the next change.
        xsearch [lindex $eventNodes 0] items item -script itemNode {
            $self Apply $itemNode
        }
    }

    # The item applied when it is a newer list than ours that opens here;
    # its stamp either way (0 for an item refused), so the reader knows what
    # the node holds.
    method Apply {itemNode} {
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc eq ""} {
            jlog inform "autofetchsync: a host list on the server was refused: not sealed"
            return 0
        }
        if {[catch {$client chatsync pteEnvelope $enc} node]} {
            jlog inform "autofetchsync: a host list on the server was refused: $node"
            return 0
        }
        set ts [::xmpp::client::drafts::stampOf $node]
        if {![string is entier -strict $ts] || $ts <= 0} {
            jlog inform "autofetchsync: a host list on the server was refused: no stamp"
            return 0
        }
        if {$ts <= [$Backend autofetch ts]} { return $ts }
        set context [list $NS [xsearch $itemNode -get @id]]
        if {[catch {$client chatsync openSealed $context $ts $node} xml opts]} {
            # One of chatsync's fixed reasons, never the list.
            if {[lindex [dict get $opts -errorcode] 1] eq "UNREADABLE"} {
                jlog debug "autofetchsync: a host list on the server is not readable here: $xml"
                return $ts
            }
            jlog inform "autofetchsync: a host list on the server was refused: $xml"
            return 0
        }
        if {[catch {$Backend autofetch applyRemote $ts $xml $self} applied]} {
            jlog inform "autofetchsync: a host list on the server was not read: $applied"
            return 0
        }
        return $ts
    }

    # -- publishing ---------------------------------------------------------

    # The list here to the node, sealed; nothing while the session is down
    # (the next <Ready> catches up) or without an identity to seal with.
    method publish {} {
        if {!$Ready || $Backend eq ""} return
        lassign [$Backend autofetch snapshot] ts xml
        if {$ts <= 0} return
        set sealed [$client chatsync sealFor "auto-download hosts" $NS $ITEM $ts $xml]
        if {$sealed eq ""} return
        $client pubsub publishPrivate $NS [j item -id $ITEM { j #as-is $sealed }] \
            $PRIVATE [mymethod OnPublishResult]
    }

    method OnPublishResult {stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        set condition [xsearch $stanza error * -get tag]
        if {$condition eq ""} { set condition unknown }
        if {$condition in {feature-not-implemented service-unavailable}} {
            if {$NoPepLogged} return
            set NoPepLogged 1
        }
        jlog inform "autofetchsync: could not publish the auto-download hosts: $condition"
    }
}
