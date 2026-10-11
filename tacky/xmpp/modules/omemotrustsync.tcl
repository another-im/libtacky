# tacky_omemotrustsync - the PEP sync behind the user's OMEMO trust
# decisions, one per account: what the user decided about a contact's
# device, or another of ours, synced to the account's other devices through
# a private node of the account
#
#   urn:tacky:omemo-trust:0   no XEP carries it (XEP-0450's trust messages
#       are reserved, `omemo auto_trust`), so the namespace is ours
#       (ROBOTS.md 7). One item, id `current`, every decision each time, as
#       a XEP-0477 (PTE) item under our mechanism urn:tacky:sealed:1, the
#       envelope chatsync.tcl's header describes, with the list as the
#       plaintext:
#         <decisions xmlns='urn:tacky:omemo-trust:0'>
#           <device jid='J' id='D' fp='F' state='S' ts='T'/>...
#         </decisions>
#       one <device/> per device decided about: J its bare JID, D its
#       device id, F the fingerprint of the key the decision is about
#       (lowercase hex, as trust_list's `fingerprint`), S `trusted` (the
#       user checked the key; never a blind trust), `untrusted`,
#       `undecided` (the user took a decision back) or `accepted` (the user
#       accepted F as the device's new key: accept_identity), T when, in
#       microseconds; and {urn:tacky:omemo-trust:0 current} as its context.
#       Sealed to the account's own devices OMEMO trusts and signed by the
#       publishing device's identity (chatsync sealFor), opened only when
#       `by` is this account and the signature verifies under a device of
#       ours the user verified (pteEnvelope, openSealed's `verified`: one
#       OMEMO would merely encrypt to under blind trust may be one the
#       server added to our list; its list is ignored). The item's own
#       stamp is when it was
#       published, past the clock and past every stamp this device has seen
#       on the node.
#
# A node of its own beside urn:tacky:omemo-chats:0 (omemochatsync.tcl): the
# two merge differently -- that list is replaced whole by a newer one, this
# one is merged decision by decision, the newest stamp winning per device --
# and a trust list of every contact's devices need not go up again for every
# chat switched, nor the other way round.
#
# Never read in clear (an item that is not sealed is refused: the server
# could otherwise trust a key of its own making), never an older list (one
# stamped no newer than the newest list this device has applied or
# published, omemo.trust_sync_ts, is ignored), and within a list an entry
# no newer than the decision kept here for its device changes nothing. What
# a decision does here is omemo.tcl's (applyRemoteDecisions, TryDecision):
# it binds only the key it names, and only once this device has itself
# pinned that key, or seen it claimed, under a bundle's signature or the
# ratchet; until then it waits, so a synced entry never pins a key. A
# decision taken here goes up at once (omemo RecordDecision -> publish), and
# a read that finds the node lacking or behind something kept here
# publishes the merged list. A list's stamp is past every decision in it, and
# a decision taken here is stamped past the last list, so a decision newer
# than the last list is one taken here since (offline, say) and goes up at
# the next read.
#
# The node is read once on <Ready> and a PEP event is read the same way. A
# device without an OMEMO identity publishes nothing and reads nothing
# (there is nothing to bind a decision to); a server without PEP or
# publish-options is told of once a connection. What the node holds that is
# refused is logged with a fixed reason, never the content.
#
# No verbs: `omemo trust` and `omemo accept_identity` are the face hosts
# call; what a synced decision changes here is told as theirs would be,
# omemo <TrustChanged> and <TrustList>.

snit::type tacky_omemotrustsync {
    option -client -readonly yes

    typevariable NS urn:tacky:omemo-trust:0
    typevariable NS_PUBSUB http://jabber.org/protocol/pubsub
    typevariable ITEM current
    typevariable STATES {trusted untrusted undecided accepted}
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

    method OnResumed {args} {
        set Ready 1
    }

    method OnDown {args} {
        set Ready 0
    }

    # An identity made after the read: nothing could be sealed then.
    method OnIdentity {args} {
        if {$Ready && [llength [$client omemo decisionsSnapshot]]} { $self publish }
    }

    # The node as read: its list merged here; ours published when the node
    # holds nothing readable, or lacks or holds older something kept here.
    method OnResult {stanza} {
        set Ready 1
        set behind 0
        set items 0
        if {[xsearch $stanza -get @type] ne "error"} {
            xsearch $stanza pubsub items item -script itemNode {
                incr items
                if {[$self Apply $itemNode]} { set behind 1 }
            }
        }
        set entries [$client omemo decisionsSnapshot]
        if {![llength $entries]} return
        set last [$self LastTs]
        if {$behind || $NodeTs == 0 || $NodeTs < $last || [Newest $entries] > $last} { $self publish }
    }

    # The newest stamp of $entries: past the last list when a decision was
    # taken here since (RecordDecision stamps past it), so not yet up.
    proc Newest {entries} {
        set n 0
        foreach e $entries { if {[dict get $e ts] > $n} { set n [dict get $e ts] } }
        return $n
    }

    method OnEvent {stanza} {
        set eventNodes [xsearch $stanza event -ns http://jabber.org/protocol/pubsub#event]
        if {[llength $eventNodes] == 0} return
        xsearch [lindex $eventNodes 0] items item -script itemNode {
            if {[$self Apply $itemNode]} { $self publish }
        }
    }

    # The newest list stamp this device applied or published.
    method LastTs {} {
        set v ""
        catch {set v [$client setting get -key omemo.trust_sync_ts]}
        expr {[string is entier -strict $v] ? $v : 0}
    }

    # The item merged here when it is a newer list that opens here. 1 when
    # what is kept here has something the list lacks or holds older (the
    # list should go up again), 0 otherwise. NodeTs takes its stamp when it
    # is sealed by this account, even when it does not open here.
    method Apply {itemNode} {
        set enc [::xmpp::client::pte::find $itemNode]
        if {$enc eq ""} {
            jlog inform "omemotrustsync: an OMEMO trust list on the server was refused: not sealed"
            return 0
        }
        if {[catch {$client chatsync pteEnvelope $enc} node]} {
            jlog inform "omemotrustsync: an OMEMO trust list on the server was refused: $node"
            return 0
        }
        set ts [::xmpp::client::drafts::stampOf $node]
        if {![string is entier -strict $ts] || $ts <= 0} {
            jlog inform "omemotrustsync: an OMEMO trust list on the server was refused: no stamp"
            return 0
        }
        $self SawStamp $ts
        if {$ts <= [$self LastTs]} { return 0 }
        set context [list $NS [xsearch $itemNode -get @id]]
        if {[catch {$client chatsync openSealed $context $ts $node verified} xml opts]} {
            set why [lindex [dict get $opts -errorcode] 1]
            if {$why eq "UNREADABLE"} {
                jlog debug "omemotrustsync: an OMEMO trust list on the server is not readable here: $xml"
            } elseif {$why eq "UNVERIFIED"} {
                # Trust decisions come only from a device the user verified.
                jlog debug "omemotrustsync: an OMEMO trust list on the server was ignored: $xml"
            } else {
                jlog inform "omemotrustsync: an OMEMO trust list on the server was refused: $xml"
            }
            return 0
        }
        if {[catch {Parse $xml} entries]} {
            jlog inform "omemotrustsync: an OMEMO trust list on the server was not read: not a list of $NS"
            return 0
        }
        $client setting set -key omemo.trust_sync_ts -value $ts
        if {[catch {$client omemo applyRemoteDecisions $entries} behind]} {
            jlog inform "omemotrustsync: an OMEMO trust list on the server was not applied: $behind"
            return 0
        }
        return $behind
    }

    method SawStamp {ts} {
        if {$ts > $NodeTs} { set NodeTs $ts }
    }

    # The entries of a <decisions/> of ours, {jid J device D fingerprint F
    # state S ts T} each: one whose jid is no bare JID, whose id is no
    # device id, whose fp is no hex key, whose state is none of ours or
    # whose ts is no positive integer left out; of two for one device the
    # newer kept. An error for XML that is no such list.
    proc Parse {xml} {
        set node [::tacky::core::xml::parse $xml]
        if {[dict get $node tag] ne "decisions" || [dict get $node ns] ne $NS} {
            error "not a list of $NS"
        }
        set out {}
        xsearch $node device -script d {
            set jid [xsearch $d -get @jid]
            set dev [xsearch $d -get @id]
            set fp [xsearch $d -get @fp]
            set state [xsearch $d -get @state]
            set ts [xsearch $d -get @ts]
            if {[catch {jid norm $jid} bare] || $bare ne $jid || [jid bare $jid] ne $jid} continue
            if {![string is entier -strict $dev] || $dev <= 0 || $dev > 0x7fffffff} continue
            if {![regexp {^[0-9a-f]{64,}$} $fp] || $state ni $STATES} continue
            if {![string is entier -strict $ts] || $ts <= 0} continue
            set k [list $jid $dev]
            if {[dict exists $out $k] && [dict get $out $k ts] >= $ts} continue
            dict set out $k [dict create jid $jid device $dev fingerprint $fp state $state ts $ts]
        }
        return [dict values $out]
    }

    # -- publishing ---------------------------------------------------------

    # Every decision kept here to the node, sealed; nothing while the
    # session is down (the next <Ready> catches up), with nothing to tell,
    # or without an identity to seal with.
    method publish {} {
        if {!$Ready} return
        set entries [$client omemo decisionsSnapshot]
        if {![llength $entries]} return
        set last [$self LastTs]
        set ts [clock microseconds]
        foreach floor [list $last $NodeTs [Newest $entries]] {
            if {$ts <= $floor} { set ts [expr {$floor + 1}] }
        }
        set xml [::tacky::core::xml::write [j decisions -ns $NS {
            foreach e $entries {
                j device -jid [dict get $e jid] -id [dict get $e device] \
                    -fp [dict get $e fingerprint] -state [dict get $e state] -ts [dict get $e ts]
            }
        }]]
        set sealed [$client chatsync sealFor "OMEMO trust decisions" $NS $ITEM $ts $xml]
        if {$sealed eq ""} return
        $client setting set -key omemo.trust_sync_ts -value $ts
        $self SawStamp $ts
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
        jlog inform "omemotrustsync: could not publish the OMEMO trust decisions: $condition"
    }
}
