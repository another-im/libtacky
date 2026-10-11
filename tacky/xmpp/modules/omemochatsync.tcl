# tacky_omemochatsync - the PEP sync behind the per-chat OMEMO choice, one
# per account: whether a chat is encrypted (omemo set_enabled) and under
# which versions (omemo set_mode), synced to the account's other devices
# through a private node of the account
#
#   urn:tacky:omemo-chats:0   no XEP carries it, so the namespace is ours
#       (ROBOTS.md 7). One item, id `current`, the whole list each time, as
#       a XEP-0477 (PTE) item under our mechanism urn:tacky:sealed:1, the
#       envelope chatsync.tcl's header describes, with the list as the
#       plaintext:
#         <chats xmlns='urn:tacky:omemo-chats:0'>
#           <chat jid='J' enabled='0|1' mode='auto|modern|legacy'/>...
#         </chats>
#       one <chat/> per chat with an explicit choice (a 1:1 chat's bare JID
#       or a room's), sorted by JID; `enabled` absent when the user never
#       switched the chat (the default decides), `mode` auto when not set;
#       and {urn:tacky:omemo-chats:0 current} as its context. Sealed to the
#       account's own devices OMEMO trusts and signed by the publishing
#       device's identity (chatsync sealFor), opened only when `by` is this
#       account and the signature verifies under a device of ours the user
#       verified (pteEnvelope, openSealed's `verified`: one OMEMO would
#       merely encrypt to under blind trust may be one the server added to
#       our list; its list is ignored). The stamp is the list's own, in
#       microseconds (the account's setting omemo.chats_ts, omemo.tcl
#       ChatChoiceChanged), so every device carries the same one for the
#       same list.
#
# Never read in clear: an item that is not sealed is refused, since the
# server could otherwise switch a chat's encryption off. Never an older
# list: one stamped no newer than the list here is ignored, so the server
# cannot replay an old "off" (the last applied, or made here, is the floor).
# A newer one replaces the choices here whole (omemo applyRemoteChats, which
# publishes nothing back and tells the hosts through omemo <Enabled>,
# <ChatState> and a room's <RoomStatus>).
#
# The node is read once on <Ready>; when it holds nothing or something
# older the list here is published to it. A PEP event is applied the same
# way while the session is up. The list is published again whenever the
# user's switch or mode changes here, once the session is ready; a change
# made while it is not waits for the next <Ready>, whose read then finds the
# node older and publishes. A list sealed but not to this device (it got its
# OMEMO identity later) counts as the node's by its stamp, so a list here no
# newer than it is not published over it. A device without an OMEMO
# identity publishes nothing (chatsync says so once a connection) and its
# choices stay on it; a server without PEP or publish-options is told of
# once a connection. What the node holds that is refused is logged with a
# fixed reason, never the content.
#
# No verbs: `omemo set_enabled` and `omemo set_mode` are the face hosts
# call.

snit::type tacky_omemochatsync {
    option -client -readonly yes

    typevariable NS urn:tacky:omemo-chats:0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable ITEM current
    typevariable MODES {auto legacy modern}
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
        if {$Ready && [$client omemo chatsTs] > $NodeTs} { $self publish }
    }

    # The node as read: an item applied when newer; ours published when the
    # node holds nothing, something older, or nothing readable.
    method OnResult {stanza} {
        set Ready 1
        if {[xsearch $stanza -get @type] ne "error"} {
            xsearch $stanza pubsub items item -script itemNode {
                $self Apply $itemNode
            }
        }
        if {[$client omemo chatsTs] > $NodeTs} { $self publish }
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
            jlog inform "omemochatsync: an OMEMO chat list on the server was refused: not sealed"
            return
        }
        if {[catch {$client chatsync pteEnvelope $enc} node]} {
            jlog inform "omemochatsync: an OMEMO chat list on the server was refused: $node"
            return
        }
        set ts [::xmpp::client::drafts::stampOf $node]
        if {![string is entier -strict $ts] || $ts <= 0} {
            jlog inform "omemochatsync: an OMEMO chat list on the server was refused: no stamp"
            return
        }
        if {$ts <= [$client omemo chatsTs]} {
            $self SawStamp $ts
            return
        }
        set context [list $NS [xsearch $itemNode -get @id]]
        if {[catch {$client chatsync openSealed $context $ts $node verified} xml opts]} {
            # One of chatsync's fixed reasons, never the list.
            set why [lindex [dict get $opts -errorcode] 1]
            if {$why eq "UNREADABLE"} {
                jlog debug "omemochatsync: an OMEMO chat list on the server is not readable here: $xml"
                $self SawStamp $ts
            } elseif {$why eq "UNVERIFIED"} {
                # A chat's encryption is switched only by a device the user
                # verified.
                jlog debug "omemochatsync: an OMEMO chat list on the server was ignored: $xml"
            } else {
                jlog inform "omemochatsync: an OMEMO chat list on the server was refused: $xml"
            }
            return
        }
        if {[catch {Parse $xml} entries]} {
            jlog inform "omemochatsync: an OMEMO chat list on the server was not read: not a list of $NS"
            return
        }
        $self SawStamp $ts
        if {[catch {$client omemo applyRemoteChats $ts $entries} err]} {
            jlog inform "omemochatsync: an OMEMO chat list on the server was not applied: $err"
        }
    }

    method SawStamp {ts} {
        if {$ts > $NodeTs} { set NodeTs $ts }
    }

    # The entries of a <chats/> of ours, {jid J enabled 0|1|"" mode M}
    # each: one whose jid is no chat's bare JID, whose enabled is no 0 or 1
    # or whose mode is no mode left out, a repeated JID kept once (its
    # first). An error for XML that is no such list.
    proc Parse {xml} {
        set node [::tacky::core::xml::parse $xml]
        if {[dict get $node tag] ne "chats" || [dict get $node ns] ne $NS} {
            error "not a list of $NS"
        }
        set out {}
        set seen {}
        xsearch $node chat -script chatNode {
            set jid [xsearch $chatNode -get @jid]
            set en [xsearch $chatNode -get @enabled]
            set mode [xsearch $chatNode -get @mode]
            if {$mode eq ""} { set mode auto }
            if {[string match {*\?join} $jid] || ![::tacky_chatsync::IsChatJid $jid]} continue
            if {$en ni {"" 0 1} || $mode ni $MODES || [dict exists $seen $jid]} continue
            dict set seen $jid 1
            lappend out [dict create jid $jid enabled $en mode $mode]
        }
        return $out
    }

    # -- publishing ---------------------------------------------------------

    # The list here to the node, sealed; nothing while the session is down
    # (the next <Ready> catches up), before any choice was stamped, or
    # without an identity to seal with.
    method publish {} {
        if {!$Ready} return
        lassign [$client omemo chatsSnapshot] ts entries
        if {$ts <= 0} return
        set xml [::tacky::core::xml::write [j chats -ns $NS {
            foreach e $entries {
                if {[dict get $e enabled] eq ""} {
                    j chat -jid [dict get $e jid] -mode [dict get $e mode]
                } else {
                    j chat -jid [dict get $e jid] -enabled [dict get $e enabled] \
                        -mode [dict get $e mode]
                }
            }
        }]]
        set sealed [$client chatsync sealFor "OMEMO chat choices" $NS $ITEM $ts $xml]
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
        jlog inform "omemochatsync: could not publish the OMEMO chat choices: $condition"
    }
}
