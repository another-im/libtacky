# tacky_chatpinsync - the PEP sync behind the chat list's pinned chats
# (chatlist.tcl pin / unpin), one per account: the pin order synced to the
# account's other devices through a private node of the account
#
#   urn:tacky:chatpins:0   no XEP carries a pin for a 1:1 chat (XEP-0469
#       pins bookmarks, rooms only), so the namespace is ours (ROBOTS.md 7).
#       One item, id `current`, the whole list each time, as a XEP-0477
#       (PTE) item under our mechanism urn:tacky:sealed:1, the envelope
#       chatsync.tcl's header describes, with the list as the plaintext:
#         <chats xmlns='urn:tacky:chatpins:0'>
#           <chat jid='J'/>...
#         </chats>
#       in pin order, first pinned first, and {urn:tacky:chatpins:0
#       current} as its context. Sealed to the account's own devices OMEMO
#       trusts and signed by the publishing device's identity (chatsync
#       sealFor), opened only when `by` is this account and the signature
#       verifies under a device of ours (pteEnvelope, openSealed): the
#       server can neither read the list nor plant one. The stamp is the
#       list's own, in microseconds (the account's setting
#       chatlist_pinned_ts, chatlist.tcl), so every device carries the same
#       one for the same list.
#
# The node is read once on <Ready>; a newer list than the one here replaces
# it whole (chatlist applyRemotePins, which publishes nothing back), an
# older or equal one is ignored, and when the node holds nothing or
# something older the list here is published to it. A PEP event does the
# same while the session is up. The list is published again whenever a pin
# or an unpin changes it here, once the session is ready; a change made
# while it is not waits for the next <Ready>, whose read then finds the node
# older and publishes. A list that is sealed but not to this device (it got
# its OMEMO identity later) counts as the node's by its stamp, so a list
# here no newer than it is not published over it.
#
# Pins made before this sync have no stamp (0). The first read on such a
# device stamps them and publishes them when the node holds no item at all;
# when it holds a list, that list wins and replaces them.
#
# A device without an OMEMO identity publishes nothing (chatsync says so
# once a connection) and its pins stay on it; a server without PEP or
# publish-options is told of once a connection. Closed chats
# (chatlist_closed) are never synced.
#
# What the node holds is checked as tagsync checks the tags list: an item
# that is not sealed, sealed by another account, not signed, or not a list
# of ours is logged with a fixed reason, never the content, and changes
# nothing; an entry whose jid is no chat JID is left out, a repeated one
# kept once.
#
# No verbs: `chatlist pin` and `unpin` are the face hosts call.

snit::type tacky_chatpinsync {
    option -client -readonly yes

    typevariable NS urn:tacky:chatpins:0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable ITEM current
    # XEP-0223: whitelist, persistent, one item.
    typevariable PRIVATE {
        pubsub#persist_items true pubsub#max_items 1
        pubsub#send_last_published_item never pubsub#access_model whitelist
    }

    variable client
    # 1 while the session is up and the node has been asked for.
    variable Ready 0
    # The newest stamp the node was seen to hold this connection, readable
    # here or not; 0 for none.
    variable NodeTs 0
    # 1 once this connection logged that the server keeps nothing private.
    variable NoPepLogged 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NS -own-only [mymethod OnEvent]
        $client caps addFeature $NS+notify
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
        $client bus subscribe $self <Disconnect> [mymethod OnDown]
        $client bus subscribe $self <Interrupted> [mymethod OnDown]
        $client bus subscribe $self omemo:<IdentityReady> [mymethod OnIdentity]
    }

    destructor {
        catch {$client pubsub unhandler $NS}
        catch {$client bus unsubscribe $self}
    }

    # -- the session --------------------------------------------------------

    method OnReady {args} {
        set NoPepLogged 0
        set Ready 0
        set NodeTs 0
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
        if {$Ready && [$client chatlist pinsTs] > $NodeTs} { $self publish }
    }

    # The node as read: an item applied when newer; ours published when the
    # node holds nothing, something older, or nothing readable. Unstamped
    # pins (made before this sync) are stamped and published only when the
    # node holds no item at all.
    method OnResult {stanza} {
        set Ready 1
        set items 0
        if {[xsearch $stanza -get @type] ne "error"} {
            xsearch $stanza pubsub items item -script itemNode {
                incr items
                $self Apply $itemNode
            }
        }
        set ts [$client chatlist pinsTs]
        if {$ts == 0} {
            if {$items || ![llength [lindex [$client chatlist pinsSnapshot] 1]]} return
            if {[catch {$client chatlist stampPins} ts]} {
                jlog inform "chatpinsync: the pinned chats could not be stamped: $ts"
                return
            }
        }
        if {$ts > $NodeTs} { $self publish }
    }

    method OnEvent {stanza} {
        set eventNodes [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event]
        if {[llength $eventNodes] == 0} return
        # A purged or deleted node holds no list; ours stays and goes back
        # up with the next change.
        xsearch [lindex $eventNodes 0] items item -script itemNode {
            $self Apply $itemNode
        }
    }

    # The item applied when it is a newer list than ours that opens here.
    # NodeTs takes its stamp when it is sealed by this account, even when it
    # does not open here; a refused item counts as nothing.
    method Apply {itemNode} {
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc eq ""} {
            jlog inform "chatpinsync: a pinned chats list on the server was refused: not sealed"
            return
        }
        if {[catch {$client chatsync pteEnvelope $enc} node]} {
            jlog inform "chatpinsync: a pinned chats list on the server was refused: $node"
            return
        }
        set ts [::xmpp::client::drafts::stampOf $node]
        if {![string is entier -strict $ts] || $ts <= 0} {
            jlog inform "chatpinsync: a pinned chats list on the server was refused: no stamp"
            return
        }
        if {$ts <= [$client chatlist pinsTs]} {
            $self SawStamp $ts
            return
        }
        set context [list $NS [xsearch $itemNode -get @id]]
        if {[catch {$client chatsync openSealed $context $ts $node} xml opts]} {
            # One of chatsync's fixed reasons, never the list.
            if {[lindex [dict get $opts -errorcode] 1] eq "UNREADABLE"} {
                jlog debug "chatpinsync: a pinned chats list on the server is not readable here: $xml"
                $self SawStamp $ts
            } else {
                jlog inform "chatpinsync: a pinned chats list on the server was refused: $xml"
            }
            return
        }
        if {[catch {Parse $xml} jids]} {
            jlog inform "chatpinsync: a pinned chats list on the server was not read: not a list of $NS"
            return
        }
        $self SawStamp $ts
        if {[catch {$client chatlist applyRemotePins $ts $jids} err]} {
            jlog inform "chatpinsync: a pinned chats list on the server was not applied: $err"
        }
    }

    method SawStamp {ts} {
        if {$ts > $NodeTs} { set NodeTs $ts }
    }

    # The chat JIDs of a <chats/> of ours, in order: one that is no chat
    # JID left out, a repeated one kept once. An error for XML that is no
    # such list.
    proc Parse {xml} {
        set node [::tacky::core::xml::parse $xml]
        if {[dict get $node tag] ne "chats" || [dict get $node ns] ne $NS} {
            error "not a list of $NS"
        }
        set jids {}
        xsearch $node chat -script chatNode {
            set jid [xsearch $chatNode -get @jid]
            if {![::tacky_chatsync::IsChatJid $jid] || $jid in $jids} continue
            lappend jids $jid
        }
        return $jids
    }

    # -- publishing ---------------------------------------------------------

    # The list here to the node, sealed; nothing while the session is down
    # (the next <Ready> catches up), for unstamped pins, or without an
    # identity to seal with.
    method publish {} {
        if {!$Ready} return
        lassign [$client chatlist pinsSnapshot] ts jids
        if {$ts <= 0} return
        set xml [::tacky::core::xml::write [j chats -ns $NS {
            foreach jid $jids { j chat -jid $jid }
        }]]
        set sealed [$client chatsync sealFor "pinned chats" $NS $ITEM $ts $xml]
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
        jlog inform "chatpinsync: could not publish the pinned chats: $condition"
    }
}
