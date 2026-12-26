if 0 {
    XEP-0359 Unique and Stable Stanza IDs: a stanza's ids and whose word
    they are. tacky_message_ids, the message module's part `stanzaids` (not
    `ids`: methods have locals of that name, and one writes over a
    component's); and after it the pure procs: the ids we make, the one a
    stored stanza carried, whether two copies under one id are one message.

    A <stanza-id by=X/> is X's word only where X says that it stamps them:
    sid:0 or an archive (mam:2) among its features, our account's or our
    server's, or a room's own. Elsewhere nobody strips a forged one. Until
    X has answered an id is taken on trust and remembered, over a drop and a
    restart; it leaves its row again if the answer is no.

    The face:
      envelope STANZA CHAT ?-server_id S? ?-own_id O?   {server own origin}
      archiveId STANZA CHAT      the id of the archive the chat is paged
                                 against, "" for none that is believed
      believed OWNER             1, 0, or "" while it has not answered; ""
                                 is our account, else a room's bare JID
      unsaid OWNER               1 where it archives and does not say whose
                                 its ids are, 0, or ""
      askOwn, ownFeatures        our account's features, asked once a stream
      ownSaid STANZA             the answer
      roomSaid -jid ROOM -info I a room's (muc:<RoomInfo>)
      roomAnswered ROOM, roomFeatures ROOM
      afterRooms COMMAND PAGE    a page of the archive handed on once the
                                 subscribed rooms in it have answered
      up, down                   the stream came, went

    Of the message module it asks ArchiveSaid (whether we have an archive),
    and tells it of a room's answer: RetryAwaitingPatches,
    `roomwalks idsSaid`, ReleaseRoomMarker, and `senders settle`. MaxProvisionalSids is there.
}

tacky::type tacky_message_ids {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    # Our account's disco#info features (askOwn), {} until known,
    # and whether they are; a joined room's (roomSaid), room bare JID
    # -> features, absent until known.
    variable OwnFeatures {}
    variable OwnFeaturesKnown 0
    variable OwnFeaturesAsked 0
    variable RoomFeatures {}
    # Stanza-ids taken while their archive's features were unknown
    # (archiveId): "" for our account's or the room's bare JID ->
    # {chatJid id ...}, demoted if the answer says the ids were not its own.
    # The first MaxProvisionalSids of them one by one, for an id put on
    # a row stored before; all of them by where the store ended as the first
    # was taken (TrustSince: owner -> the store's endMark). That is in the
    # account's store too (module sids_on_trust): what is on trust is so over
    # a drop and a restart, until its archive answers.
    variable ProvisionalSids {}
    variable TrustSince {}
    typevariable TRUST sids_on_trust
    # Pages of our own archive held until the subscribed rooms whose copies
    # they hold have answered their disco#info (afterRooms): token ->
    # {rooms command mamResult}.
    variable RoomInfoWaits {}
    variable RoomInfoWaitSeq 0

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # A fresh stream: what our account's services say they do is asked
    # again, when first needed (askOwn).
    method up {} {
        set OwnFeatures {}
        set OwnFeaturesKnown 0
        set OwnFeaturesAsked 0
    }
    # The stream went: the rooms are asked anew.
    method down {} {
        set RoomFeatures {}
    }

    # Whether a room has said what it does, and what.
    method roomAnswered {room} { dict exists $RoomFeatures $room }
    method roomFeatures {room} { dict get $RoomFeatures $room }

    # Our account's own disco#info (its bare JID, where the PEP service and
    # the account archive advertise): what mds Publish and believed
    # check. Asked once a session, the first time either needs it; {} until
    # the answer. A result with no <query/> in it answers nothing and leaves
    # the features unknown.
    method askOwn {} {
        if {$OwnFeaturesKnown || $OwnFeaturesAsked} return
        if {[catch {$client cget -jid} me] || $me eq ""} return
        set OwnFeaturesAsked 1
        ::tacky::disco::ask $client [jid bare $me] [mymethod ownSaid]
    }

    # Our account's own features as its disco#info said them this session,
    # {} until the answer (mds Publish).
    method ownFeatures {} { return $OwnFeatures }

    # The sorted features of a disco#info answer, or "unknown" for an error or a
    # result that carries no <query/> -- no answer at all, rather than an entity
    # with no features.
    proc DiscoFeatures {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} { return unknown }
        set q [xsearch $stanza query -ns http://jabber.org/protocol/disco#info]
        if {[llength $q] == 0} { return unknown }
        lsort -unique [xsearch [lindex $q 0] feature -gather @var]
    }

    method ownSaid {stanza} {
        set feats [DiscoFeatures $stanza]
        if {$feats eq "unknown"} return
        set OwnFeatures $feats
        set OwnFeaturesKnown 1
        $message ArchiveSaid $feats
        $self Settle ""
    }

    # A room's disco#info, as muc fetched and told it (muc <RoomInfo>, one
    # query per room for both modules): its features say whether its
    # stanza-ids are its own.
    method roomSaid {args} {
        set info [dict get $args -info]
        if {![dict getdef $info fetched 0]} return
        if {[catch {jid norm [jid bare [dict get $args -jid]]} room]} return
        dict set RoomFeatures $room [dict get $info features]
        $message RetryAwaitingPatches ${room}?join
        $self Settle $room
        $message roomwalks idsSaid $room
        $message ReleaseRoomMarker $room
        $message senders settle
    }

    # XEP-0359 §3.1: a <stanza-id by=X/> is X's word only when X says it
    # stamps them: urn:xmpp:sid:0 in its disco#info, or urn:xmpp:mam:2,
    # whose archive stamps every message it keeps (XEP-0313 §5.1.2). $owner
    # is "" for our account (its bare JID's features, or our server's) or a
    # room's bare JID. 1 or 0, or "" while the answer is not in.
    method believed {owner} {
        if {$owner eq ""} {
            # Our server's domain can only vouch; the account's own answer
            # (where the archive advertises) is the one that can say no.
            set f $OwnFeatures
            catch {lappend f {*}[$client caps server_features]}
            if {"urn:xmpp:sid:0" in $f || "urn:xmpp:mam:2" in $f} { return 1 }
            if {!$OwnFeaturesKnown} {
                $self askOwn
                return ""
            }
            return 0
        } elseif {[dict exists $RoomFeatures $owner]} {
            set f [dict get $RoomFeatures $owner]
        } else {
            return ""
        }
        expr {"urn:xmpp:sid:0" in $f || "urn:xmpp:mam:2" in $f}
    }

    # Whether $owner (as `believed` takes it) says that it archives and not
    # whose its ids are: mam:2 without sid:0. 1 or 0, or "" while the answer
    # is not in.
    method unsaid {owner} {
        if {$owner eq ""} {
            if {!$OwnFeaturesKnown} { return "" }
            set f $OwnFeatures
            catch {lappend f {*}[$client caps server_features]}
        } elseif {[dict exists $RoomFeatures $owner]} {
            set f [dict get $RoomFeatures $owner]
        } else {
            return ""
        }
        expr {"urn:xmpp:mam:2" in $f && "urn:xmpp:sid:0" ni $f}
    }

    # The answer is in: ids taken on trust from an archive that turns out not
    # to stamp them are anyone's, and leave the rows they were put on.
    method Settle {owner} {
        set trust [$self believed $owner]
        if {$trust eq ""} return
        set held [dict getdef $ProvisionalSids $owner {}]
        dict unset ProvisionalSids $owner
        set mark [$self TrustMark $owner]
        if {$mark eq ""} return
        if {$trust eq "0"} {
            foreach {chatJid id} $held {
                $store demote $chatJid $id
            }
            $store demoteSince $mark [if {$owner ne ""} {string cat $owner ?join}]
        }
        dict unset TrustSince $owner
        if {[catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
                [$client account_id] $TRUST by:$owner]]} err]} {
            jlog warn "stanza-id: what '$owner' said of its ids was not kept: $err"
        }
    }

    # Since where in the store ids of $owner are on trust, or "".
    method TrustMark {owner} {
        if {[dict exists $TrustSince $owner]} { return [dict get $TrustSince $owner] }
        set mark ""
        catch {set mark [[$client store] module_get_text [$client account_id] $TRUST by:$owner]}
        if {[catch {llength $mark} n] || $n != 4} { return "" }
        dict set TrustSince $owner $mark
        return $mark
    }

    # An id of $owner's goes on trust to $chatJid. The mark is in the store
    # before the row is.
    method TakeOnTrust {owner chatJid id} {
        if {[$self TrustMark $owner] eq ""} {
            set mark [$store endMark]
            dict set TrustSince $owner $mark
            if {[catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
                    [$client account_id] $TRUST by:$owner $mark]]} err]} {
                jlog warn "stanza-id: that ids of '$owner' are on trust was not kept: $err"
            }
        }
        # Appended in place, as ProvisionalOwn is.
        if {[llength [dict getdef $ProvisionalSids $owner {}]] < 2 * $::tacky_message::MaxProvisionalSids} {
            dict lappend ProvisionalSids $owner $chatJid $id
        }
    }

    # A page of our own archive ($mamResult, for $command) holding copies
    # of a subscribed room's messages (MUC/Sub: the event wrapper, or a
    # groupchat to or from the room) is filed once each such room has
    # answered its disco#info, as the room's live events wait for it (muc
    # HoldForSubRoomInfo). Until it answers the room vouches for no
    # occupant id (TrustsOccupantId), so a page read before it filed its
    # messages with none and dropped their authors' corrections, which
    # nothing ties to an author then (ParseCorrection); and a later
    # correction from the room's archive or live, read with the id, no
    # longer matched the row and was kept as a message of its own: the
    # 1.4.0-rc6 thread view showing a bot's answer twice. A room that
    # answered already, or whose question is not held (muc SUB_HELD_MAX),
    # holds nothing; the answer, an error or the stream's end releases it.
    method afterRooms {command mamResult} {
        set waiting {}
        if {![dict exists $mamResult error]} {
            set token [incr RoomInfoWaitSeq]
            foreach room [$self SubscribedRoomsOf [dict getdef $mamResult messages {}]] {
                if {![catch {$client muc RoomInfoOf $room} info] && [dict get $info fetched]} continue
                if {[catch {$client muc SubRoom $room}]} continue
                if {![catch {$client muc HoldForSubRoomInfo $room \
                        [mymethod RoomIn $token $room]} held] && $held} {
                    lappend waiting $room
                }
            }
        }
        if {![llength $waiting]} {
            uplevel #0 [list {*}$command $mamResult]
            return
        }
        jlog debug "catch-up: a page waits for the disco#info of $waiting"
        dict set RoomInfoWaits $token [list $waiting $command $mamResult]
    }

    method RoomIn {token room} {
        if {![dict exists $RoomInfoWaits $token]} return
        lassign [dict get $RoomInfoWaits $token] waiting command mamResult
        set waiting [lsearch -all -inline -not -exact $waiting $room]
        if {[llength $waiting]} {
            dict set RoomInfoWaits $token [list $waiting $command $mamResult]
            return
        }
        dict unset RoomInfoWaits $token
        uplevel #0 [list {*}$command $mamResult]
    }

    # The subscribed rooms (MUC/Sub) whose copies the archive results
    # $resultNodes hold: the bare JID a mucsub event wrapper comes from,
    # or the room a groupchat comes from or goes to; each once.
    method SubscribedRoomsOf {resultNodes} {
        set rooms [dict create]
        foreach resultNode $resultNodes {
            set msgNode [lindex [xsearch $resultNode forwarded -ns urn:xmpp:forward:0 message] 0]
            if {$msgNode eq ""} continue
            set peers [list [xsearch $msgNode -get @from]]
            if {[xsearch $msgNode -get @type] eq "groupchat"} {
                lappend peers [xsearch $msgNode -get @to]
            } elseif {[xsearch $msgNode event -ns http://jabber.org/protocol/pubsub#event] eq ""} {
                continue
            }
            foreach peer $peers {
                if {$peer eq "" || ![jid valid $peer]} continue
                set room [jid norm [jid bare $peer]]
                if {[dict exists $rooms $room]} continue
                if {![catch {$client muc Subscribed $room} sub] && $sub} { dict set rooms $room 1 }
            }
        }
        dict keys $rooms
    }

    # {serverId ownId originId} off a <message>, derived once for the dedup
    # check and the parser. Callers override -server_id (MAM <result @id>)
    # and -own_id (live carbon). Otherwise server_id from <stanza-id>;
    # origin_id from <origin-id>, else @id; own_id from @id when the stanza
    # is from our own bare JID (it equals the own_id we stored on send, so
    # the row confirms rather than duplicates).
    method envelope {msgNode chatJid args} {
        if {[dict exists $args -server_id]} {
            set serverId [dict get $args -server_id]
        } else {
            set serverId [$self archiveId $msgNode $chatJid]
        }
        set originId [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id]
        if {$originId eq ""} {
            set originId [xsearch $msgNode -get @id]
        }
        if {[dict exists $args -own_id]} {
            set ownId [dict get $args -own_id]
        } else {
            set rawFrom [xsearch $msgNode -get @from]
            if {$rawFrom ne "" && [jid bare $rawFrom] eq [jid bare [$client cget -jid]]} {
                set ownId [xsearch $msgNode -get @id]
                # One of ours sent with no id (an older direct invitation has none)
                # is ours all the same: its origin-id, else the archive's id, so it is
                # never filed as come to us (else a restart would notify each of our
                # own invitations from the archive's copies).
                # Only a device's (a resource): what our server sends from
                # the bare JID (PEP events) is no message of ours.
                if {$ownId eq "" && [jid resource $rawFrom] ne ""} {
                    set ownId $originId
                    if {$ownId eq "" && $serverId ne ""} { set ownId archive:$serverId }
                }
            } else {
                set ownId ""
            }
        }
        return [list $serverId $ownId $originId]
    }

    # The <stanza-id> of the archive this chat is paged against: the room for
    # groupchat, our own account otherwise (MUC PMs are queried -with). A
    # server only strips stanza-ids claiming to be itself (XEP-0359 3), so a
    # foreign `by` is peer-supplied: honouring one lets a peer replay a past
    # archive id and have the genuine message dropped as a duplicate.
    #
    # And only when that archive says it stamps stanza-ids (believed): one
    # that does not never strips a forged one either. Until its disco#info
    # answers, an id is taken on trust and remembered (TakeOnTrust), to
    # be taken back if the answer is no.
    method archiveId {msgNode chatJid} {
        # The invite a room relays to us sits in its chat but was never the
        # room's traffic: it is in our account's archive.
        if {[regexp {(.*)\?join$} $chatJid -> roomJid]
                && [xsearch $msgNode -get @type] eq "groupchat"} {
            set owner $roomJid
            set key [jid norm [jid bare $roomJid]]
        } else {
            set owner [$client cget -jid]
            set key ""
        }
        # XEP-0359 §3 allows one per `by`. Two are a forged one the server
        # left in (Prosody keeps a sender's) and its own: the archive
        # stamps after it strips what it does, so the last is its own.
        set ids {}
        foreach node [xsearch $msgNode stanza-id -ns urn:xmpp:sid:0] {
            set by [xsearch $node -get @by]
            if {[jid valid $by] && [jid matches-bare $by $owner]} {
                lappend ids [xsearch $node -get @id]
            }
        }
        if {[llength $ids] > 1} {
            jlog warn "stanza-id: [llength $ids] by [jid bare $owner] on one message from\
                '[xsearch $msgNode -get @from]'; taking the last"
        }
        set id [lindex $ids end]
        if {$id eq ""} { return "" }
        set trust [$self believed $key]
        if {$trust eq "0"} { return "" }
        if {$trust eq ""} { $self TakeOnTrust $key $chatJid $id }
        return $id
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_ids { namespace path [list ::tacky_message {*}[namespace path]] }

# A fresh id for a stanza we send, its @id and its XEP-0359 origin-id: a
# random UUID (RFC 9562 version 4), as XEP-0359 §2.1 recommends, which says
# nothing of when it was sent and cannot be guessed (XEP-0359 §3, XEP-0424
# §5.2: globally unique). The row's key stays the send's `clock
# microseconds`. rand() stands in where the CSPRNG is missing (an id is
# no secret, but such ids can be guessed): said once in the log.
proc new_wire_id {} {
    if {[catch {::tacky::omemo::random 16} r] || [string length $r] != 16} {
        if {![info exists ::tacky_message_weak_ids]} {
            set ::tacky_message_weak_ids 1
            jlog warn "message: no CSPRNG (::tacky::omemo::random): stanza ids come from rand() and can be guessed"
        }
        set r ""
        for {set i 0} {$i < 16} {incr i} {
            append r [binary format c [expr {int(rand() * 256)}]]
        }
    }
    binary scan $r H* hex
    set hex [string replace $hex 12 12 4]
    set hex [string replace $hex 16 16 [string index 89ab [expr {"0x[string index $hex 16]" & 3}]]]
    return [string range $hex 0 7]-[string range $hex 8 11]-[string range $hex 12 15]-[string range $hex 16 19]-[string range $hex 20 31]
}

# The 'id' attribute a stored incoming row's stanza carried -- what a XEP-0333
# marker names in a 1:1 -- read off its raw_xml (the decrypted form for
# OMEMO keeps the outer attributes); the origin-id when there is no stanza
# to read, which is the @id wherever the sender sent no <origin-id/>.
proc RowStanzaId {row} {
    set node [RawNode [dict getdef $row raw_xml ""]]
    if {$node ne ""} {
        set id [xsearch $node -get @id]
        if {$id ne ""} { return $id }
    }
    return [dict getdef $row origin_id ""]
}

# Whether the row holding a stanza-id (its origin_id and from_jid) is another
# message than one from $fromJid with origin-id (or @id) $originId: another
# author, or both origin-ids known and different. A resource on the row's
# (a row from before authors were stored bare) or a bare JID's case is no
# difference.
proc SidHolderDiffers {heldOrigin heldFrom fromJid originId} {
    if {![catch {jid bare $heldFrom} b]} { set heldFrom $b }
    expr {![string equal -nocase $heldFrom $fromJid]
        || ($heldOrigin ne "" && $originId ne "" && $heldOrigin ne $originId)}
}

# Whether a stored row ($held: its origin_id, from_jid and body) is the
# message of an archive copy from $fromJid with origin-id (or @id)
# $originId and body $body (message.tcl RearchivedRow): the same author,
# and the same origin-id, or with either missing the same body.
proc RearchivedSame {held fromJid originId body} {
    set heldOrigin [dict get $held origin_id]
    if {[SidHolderDiffers $heldOrigin [dict get $held from_jid] $fromJid $originId]} { return 0 }
    if {$heldOrigin ne "" && $originId ne ""} { return 1 }
    expr {$body ne "" && [dict get $held body] eq $body}
}
