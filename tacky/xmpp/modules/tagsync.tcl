# tacky_tagsync - the PEP sync behind the tags module (tags.tcl), one per
# account: the installation's custom tags, synced to the user's other
# devices through this account's private node
#
#   urn:tacky:tags:0   one item, id `current`, the whole list each time,
#       as a XEP-0477 (PTE) item under our mechanism urn:tacky:sealed:1,
#       the envelope chatsync.tcl's header describes:
#         <encrypted xmlns='urn:xmpp:pte:0' by='<account>'
#                    type='urn:tacky:sealed:1'>
#           <sealed xmlns='urn:tacky:sealed:1' ts='RFC3339' usec='N'>...
#         </encrypted>
#       with the list's XML (tags.tcl Serialize) as the plaintext and
#       {urn:tacky:tags:0 current} as its context (the associated data
#       and the signature bind node and item id, so neither a draft nor a
#       mute list ever reads as a tags list nor the other way round). Sealed
#       to the account's own devices OMEMO trusts and signed by the
#       publishing device's identity (chatsync sealFor), opened only when
#       `by` is this account and the signature verifies under a device of
#       ours (pteEnvelope, openSealed): the server, which holds the node,
#       can neither read the list nor plant one. The stamp is the list's
#       own (tags.tcl Ts), so every account's item carries the same one for
#       the same list.
#     Read for one release, never written: the list as v0.9.9-alpha4
#       published it, a bare <draft xmlns='urn:tacky:drafts:1'/> envelope
#       with the node's namespace as its context. An alpha4 device does not
#       read the PTE item; it sees no newer list until it upgrades.
#
# The node is read once on <Ready>; a newer item than the list here is
# applied (tags applyRemote, which passes it on to the other accounts'
# nodes), an older or equal one is ignored, and when the node holds nothing
# or something older the list here is published to it. A PEP event does the
# same while the session is up. The list is published again whenever it
# changes here (tags Publish -> publish), once the session is ready; a
# change made while it is not waits for the next <Ready>, whose read then
# finds the node older and publishes. A device without an OMEMO identity
# publishes nothing (chatsync says so once), and a server without PEP or
# publish-options is told of once a connection, like the mute list.
#
# No verbs: `tags` is the face hosts call.

snit::type tacky_tagsync {
    option -client -readonly yes

    typevariable NS urn:tacky:tags:0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable ITEM current
    # XEP-0223: whitelist, persistent, one item.
    typevariable PRIVATE {
        pubsub#persist_items true pubsub#max_items 1
        pubsub#send_last_published_item never pubsub#access_model whitelist
    }

    variable client
    # The backend whose tags module this syncs for, reached as `$Backend tags`;
    # "" when the client has no backend (a bare test client): nothing is
    # synced then.
    variable Backend ""
    # 1 while the session is up and the node has been asked for.
    variable Ready 0
    # 1 once this connection logged that the server keeps nothing private.
    variable NoPepLogged 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set backend [$client cget -owner]
        if {[info commands $backend] ne "" && ![catch {$backend tags attach $self}]} {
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
        catch {$Backend tags detach $self}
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
        if {$Ready && $Backend ne "" && [$Backend tags ts] > 0} { $self publish }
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
        if {[$Backend tags ts] > $newest && [$Backend tags ts] > 0} { $self publish }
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
    # its stamp either way (0 for no envelope), so the reader knows what
    # the node holds.
    method Apply {itemNode} {
        # The PTE envelope (this release on), whose context is the node and
        # the item's id; else the sealed <draft/> of urn:tacky:drafts:1
        # v0.9.9-alpha4 published, whose context is the node's namespace,
        # read for one release.
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc ne ""} {
            if {[catch {$client chatsync pteEnvelope $enc} node]} {
                jlog inform "tagsync: a tags list on the server was refused: $node"
                return 0
            }
            set context [list $NS [xsearch $itemNode -get @id]]
        } else {
            set envelopes [xsearch $itemNode draft -ns $::xmpp::client::drafts::NS_SEALED]
            if {[llength $envelopes] == 0} { return 0 }
            set node [lindex $envelopes 0]
            set context $NS
        }
        set ts [::xmpp::client::drafts::stampOf $node]
        if {$ts <= [$Backend tags ts]} { return $ts }
        if {[catch {$client chatsync openSealed $context $ts $node} xml]} {
            # One of chatsync's fixed reasons, never the list.
            jlog inform "tagsync: a tags list on the server was refused: $xml"
            return 0
        }
        if {[catch {$Backend tags applyRemote $ts $xml $self} applied]} {
            jlog inform "tagsync: a tags list on the server was not read: $applied"
            return 0
        }
        return $ts
    }

    # -- publishing ---------------------------------------------------------

    # The list here to the node, sealed; nothing while the session is down
    # (the next <Ready> catches up) or without an identity to seal with.
    method publish {} {
        if {!$Ready || $Backend eq ""} return
        lassign [$Backend tags snapshot] ts xml
        set sealed [$client chatsync sealFor "tags" $NS $ITEM $ts $xml]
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
        jlog inform "tagsync: could not publish the tags: $condition"
    }
}
