if 0 {
    tacky_message_sender - who sent a room's message, whether it is ours,
    and who may change it: the message module's part `senders` (not `sender`:
    methods have locals of that name, and one writes over a component's).

    In a room a nick is no identity: it is left and taken again. So
      where the room vouches for occupant ids (XEP-0421) the id says who,
          whatever the nick; while ours there is not known, a line with an
          id is ours only if the room shows the live sender's own JID
      where it does not, a live line is the nick's who is present, ours
          under our nick; history under our nick is ours only by the id of
          a send of ours, and anybody else's in it is nobody's
    In a one-to-one chat it is the bare JID, and a carrier's message has the
    author it signed.

    A stored row is changed (corrected, taken back) by its author: the same
    occupant id; or, where the row has none, the nick, by who has held it
    since before the row came (mayChange).

    The face:
      resolve CHAT STANZA        {sender_id is_own ?here_since? ?nick
                                 nick_since?}
      mayChange CHAT SENDER OCC FROM OWN ?TS?   by `resolve`'s dict, with
                                 `from`, the stanza's, added; and the
                                 row's fields
      occupantOf STANZA, rowOccupant CHAT ROW   "" where nobody vouches
      myNick ROOM, myOccupant ROOM, isMine ROOM OCC
      nickIsOurs CHAT STANZA     a line under our nick, with no id
      nickHeldSince ROOM NICK STANZA ?ANYROOM?   by who sends it live
      copyIsOurs CHAT STANZA OCC the room's copy of a message
      subscribedOwnId ROOM STANZA    our own id for a line of ours, or "":
      archivedOwnId CHAT STANZA      of a room subscribed to; of the archive;
      pendingOwnId CHAT STANZA       of a send that waits
      archivedLater CHAT SID STANZA  a line that may be ours, held until the
      replayedLater CHAT STANZA      room and our own id there are in
      settle                         they may be (the bus, ids.tcl)

    Of the message module it asks EmitMessagePatch and EmitTail, when a row
    turns out ours. MaxProvisionalOwn is there.
}

tacky::type tacky_message_sender {
    option -client -readonly yes
    option -message -readonly yes
    # The message store (messagestore.tcl).
    option -store -readonly yes

    variable client
    variable message
    variable store

    # A room's archived messages that carry an occupant id, read before the
    # room vouched for ids or ours there was known (archivedLater):
    # room chat -> {serverId occupantId ownId ...}, at most
    # MaxProvisionalOwn a room. Kept over a reconnect: the rows stay
    # filed as they were until the room's ids are in.
    variable ProvisionalOwn {}

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
        set store $options(-store)
    }

    # ---- who sent it -------------------------------------------------------

    # Resolve who sent a stanza into {sender_id is_own}. sender_id is the
    # stable identity to key/compare on: bare jid in 1:1, XEP-0421
    # occupant-id in a MUC. is_own carries the fail-open-to-nick policy, so
    # it is not derivable from sender_id alone (in a non-0421 room every
    # occupant-id is "", including ours). The display label is a per-feature
    # concern the caller attaches from the nick it already holds.
    method resolve {chatJid msgNode} {
        set rawFrom [xsearch $msgNode -get @from]
        if {![IsMucChatJid $chatJid]} {
            set bare [jid norm [jid bare $rawFrom]]
            return [dict create sender_id $bare \
                is_own [expr {$bare eq [jid bare [$client cget -jid]]}]]
        }
        regsub {\?join$} $chatJid {} roomJid
        set roomJid [jid bare $roomJid]
        # A carrier's message ("Carriers") says who wrote it by its own
        # signature, whatever the room says of the nick.
        if {[dict getdef $msgNode carrier_author ""] ne ""} {
            return [dict create sender_id [dict get $msgNode carrier_author] is_own 0]
        }
        set occ [$self occupantOf $msgNode]
        set myOcc [$self myOccupant $roomJid]
        set nick [jid resource $rawFrom]
        # As muc.tcl's OnGroupchatMessage: a stanza with an occupant-id is
        # ours only by that id, and never while ours is unknown (nick
        # equality would let another occupant take our nick) unless the
        # room shows the live sender's real JID (OwnByRealJid); without
        # one, by that JID, else by nick.
        set byJid ""
        catch {set byJid [$client muc OwnByRealJid $roomJid $nick $msgNode]}
        if {$occ ne "" && [$self isMine $roomJid $occ]} {
            set isOwn 1
        } elseif {$occ ne "" && $myOcc ne ""} {
            set isOwn 0
        } elseif {$byJid ne ""} {
            set isOwn $byJid
        } elseif {$occ ne ""} {
            set isOwn 0
        } else {
            set myNick [$self myNick $roomJid]
            set isOwn [expr {$myNick ne "" && $nick eq $myNick
                && [$self nickIsOurs $chatJid $msgNode]}]
        }
        # Key on the occupant-id whenever the stanza carries one (stable, ours
        # and peers'); else our nick for our own row (fail-open); else, in a
        # room that vouches for no occupant ids, the nick of an occupant
        # present now when the stanza is live (nickHeldSince: XEP-0308 §5,
        # XEP-0424 and XEP-0444 go by the full JID there); else "" - a
        # remote sender with no stable identity, which the caller drops.
        # A room's live stanza with an occupant-id also says since when its
        # nick has been that occupant's (nick_since): a row the room
        # stamped no id on (read before its disco#info answered) is
        # matched by that nick, as in a room that vouches for none.
        set since ""
        if {$occ ne ""} {
            set senderId $occ
            if {!$isOwn && [IsRoomChatJid $chatJid]} {
                set nickSince [$self nickHeldSince $roomJid $nick $msgNode 1]
            }
        } elseif {$isOwn} {
            set senderId $nick
        } else {
            set since [$self nickHeldSince $roomJid $nick $msgNode]
            set senderId [if {$since ne ""} {string cat $nick} else {string cat ""}]
        }
        set d [dict create sender_id $senderId is_own $isOwn]
        if {$since ne ""} { dict set d here_since $since }
        if {[info exists nickSince] && $nickSince ne ""} {
            dict set d nick $nick
            dict set d nick_since $nickSince
        }
        return $d
    }

    # When the occupant now in $roomJid under $nick came in (muc.tcl
    # HereSince), where $msgNode is a live stanza (no <delay/>, not the
    # archive's) of a room that vouches for no occupant ids; else "". Live,
    # a nick is one occupant's, and that occupant has been the same one
    # since then: XEP-0308 §5 lets a room's correction go by the nick for a
    # message received since its sender joined, and no earlier one (a nick
    # left and taken again is somebody else). History and the archive
    # cannot say who held the nick, and stay dropped. $anyRoom 1 asks it
    # of a room that vouches for ids too (resolve's nick_since).
    method nickHeldSince {roomJid nick msgNode {anyRoom 0}} {
        if {$nick eq "" || [dict getdef $msgNode archived 0]
                || [llength [xsearch $msgNode delay -ns urn:xmpp:delay]]} { return "" }
        if {!$anyRoom && ([catch {$client muc TrustsOccupantId $roomJid} t] || $t)} { return "" }
        if {[catch {$client muc HereSince -jid $roomJid -nick $nick} since]} { return "" }
        return $since
    }

    # Whether a room's stanza with no occupant-id to go by, from the nick we
    # hold, is ours. Live it is: nicks are unique among those present. But
    # history -- a room's replay on join (<delay/>) or its archive
    # (ParseResultNode marks the node `archived`) -- may be whoever held the
    # nick before us, and is ours only when its origin-id or id names a send
    # of ours stored in that chat.
    method nickIsOurs {chatJid msgNode} {
        if {![dict getdef $msgNode archived 0]
                && ![llength [xsearch $msgNode delay -ns urn:xmpp:delay]]} { return 1 }
        foreach id [list [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id] \
                [xsearch $msgNode -get @id]] {
            if {$id ne "" && [$store rowByOwnId $chatJid $id] ne ""} { return 1 }
        }
        return 0
    }

    # ---- who may change it -------------------------------------------------

    # True iff a stanza from $chatJid may correct/retract a stored target:
    # same occupant-id in a room, the same occupant JID in a room's private
    # chat (and the same occupant-id where both carry one), same bare jid
    # in 1:1. `sender` is a
    # resolve dict for the incoming stanza. Also authorizes our own
    # correction of our own message via is_own - our sent messages may carry
    # no stored occupant_id yet (backfilled only when their echo confirms).
    # In a room that vouches for no occupant ids (resolve's
    # here_since), the same nick on a row that came in no earlier than its
    # sender did ($targetTs, the row's timestamp).
    method mayChange {chatJid sender targetOcc targetFrom targetOwn {targetTs ""}} {
        if {[dict get $sender is_own] && $targetOwn} { return 1 }
        if {[IsMucChatJid $chatJid] && ![IsRoomChatJid $chatJid]} {
            # A room's private chat (room/nick): all of it is the one
            # occupant JID the chat is, which the room may stamp no
            # occupant-id on (XEP-0308 §5: the same full JID), so a
            # correction from that JID patches the partner's row, and one
            # carrying an occupant-id must carry the row's when it has one.
            # From our own bare JID (a carbon of our other device's) it
            # patches ours alone.
            set from [dict getdef $sender from ""]
            if {![jid valid $from]} { return 0 }
            if {[jid norm [jid bare $from]] eq [jid norm [jid bare [$client cget -jid]]]} {
                return $targetOwn
            }
            if {$targetOwn} { return 0 }
            set sid [dict get $sender sender_id]
            # Another nick: the same person only by the occupant-id the
            # room vouches for (the chat followed them, pmchats.tcl).
            if {[jid norm $from] ne [jid norm $targetFrom]} {
                return [expr {![dict exists $sender here_since]
                    && [$client muc SameOccupant [jid bare $chatJid] $sid $targetOcc]}]
            }
            if {![dict exists $sender here_since] && $sid ne "" && $targetOcc ne ""} {
                return [$client muc SameOccupant [jid bare $chatJid] $sid $targetOcc]
            }
            return 1
        }
        if {[IsMucChatJid $chatJid]} {
            set sid [dict get $sender sender_id]
            if {[dict exists $sender here_since]} {
                return [expr {$sid ne "" && $targetOcc eq "" && !$targetOwn
                    && $targetTs ne "" && $targetTs >= [dict get $sender here_since]
                    && [jid resource $targetFrom] eq $sid}]
            }
            if {$targetOcc eq "" && !$targetOwn && [dict exists $sender nick_since]} {
                # A row with no occupant-id in a room that vouches for them:
                # the occupant present under its nick since before it came.
                return [expr {$targetTs ne "" && $targetTs >= [dict get $sender nick_since]
                    && [jid resource $targetFrom] eq [dict get $sender nick]}]
            }
            return [$client muc SameOccupant [jid bare [regsub {\?join$} $chatJid {}]] $sid $targetOcc]
        }
        set from [jid norm [jid bare [dict get $sender from]]]
        return [expr {$from eq [jid norm [jid bare $targetFrom]]}]
    }

    # ---- who we are there --------------------------------------------------

    # Our nick and our stable id in a groupchat: the XEP-0045 room we are
    # in by presence. "" when it does not know.
    method myNick {roomJid} {
        set nick [$client muc my_nick -jid $roomJid]
        # A MUX channel we are not in: its room's, one for all its channels.
        if {$nick eq ""} { set nick [$client ask of ownNick $roomJid] }
        return $nick
    }

    # A MUX channel's is its room's, one for all its channels (the MUX
    # design §3.2): what the room's native join said, where the channel's
    # own self-presence has not said it yet and the channel vouches for ids.
    method myOccupant {roomJid} {
        set mine [$client muc my_occupant_id -jid $roomJid]
        if {$mine eq "" && ![catch {$client muc TrustsOccupantId $roomJid} t] && $t} {
            set mine [$client ask of ownOccupant $roomJid]
        }
        return $mine
    }

    # Whether an occupant id of the room, one it vouches for, is ours: the
    # one it knows us by now, or one it paired with our own real JID (muc
    # OccupantIsMe), as the id we had before it gave everybody a new one.
    method isMine {roomJid occ} {
        if {$occ eq ""} { return 0 }
        if {![catch {$self myOccupant $roomJid} mine] && $mine eq $occ} { return 1 }
        expr {![catch {$client muc OccupantIsMe $roomJid $occ} is] && $is}
    }

    # ---- an occupant id ----------------------------------------------------

    # The stanza's XEP-0421 occupant-id, or "" unless it comes from a room
    # that vouches for it (muc.tcl TrustsOccupantId): elsewhere it is the
    # sender's own word. An id the room handed to someone else since it
    # showed whose it was (muc OccupantIdTaken) reads as an id of its own,
    # so its new holder is not taken for the one before.
    method occupantOf {msgNode} {
        if {[dict getdef $msgNode carrier_author ""] ne ""} { return [dict get $msgNode carrier_author] }
        set occ [stanza_occupant_id $msgNode]
        if {$occ eq ""} { return "" }
        set from [xsearch $msgNode -get @from]
        if {![jid valid $from]} { return "" }
        if {[catch {$client muc TrustsOccupantId [jid bare $from]} ok] || !$ok} {
            return ""
        }
        if {![catch {$client muc OccupantIdTaken [jid bare $from] [jid resource $from] $occ $msgNode} by]
                && $by ne ""} {
            return "$occ $by"
        }
        return $occ
    }

    # The occupant id a room's row is its author's by (XEP-0421): its
    # occupant_id, else, for a peer's row read while the room vouched for
    # none yet (its disco#info not in: a MUC/Sub page or event read before
    # it answered, a store from before 1.4.0-rc7), the one its stanza
    # (raw_xml) carries, once the room vouches for occupant ids: such a
    # room stamps its own on what it relays and drops any a sender wrote.
    # Without it the author's correction, read with the id, matched no
    # author and stayed a message of its own beside the one it corrects.
    method rowOccupant {chatJid row} {
        set occ [dict get $row occupant_id]
        if {$occ ne "" || ![IsRoomChatJid $chatJid] || [dict get $row own_id] ne ""} {
            return $occ
        }
        regsub {\?join$} $chatJid {} room
        if {[catch {$client muc TrustsOccupantId $room} t] || !$t} { return "" }
        set node [RawNode [dict getdef $row raw_xml ""]]
        if {$node eq ""} { return "" }
        stanza_occupant_id $node
    }

    # ---- whether it is ours ------------------------------------------------

    # The own id of a subscribed room's message when it is ours, else "".
    # Ours is what carries the origin-id of a send of ours in the room's
    # chat still pending (the service's echo of it: muc.tcl learns our
    # occupant id off the one that confirms the send; an origin-id is any
    # occupant's to copy, so a confirmed send's is no proof), what carries
    # our occupant id where the room vouches for them, or, in a room that
    # stamps none, what comes from the nick we subscribed with, which the
    # service holds for us as a joined room does an occupant's.
    method subscribedOwnId {room stanza} {
        set chatJid ${room}?join
        set originId [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
        if {$originId ne ""} {
            set row [$store rowByOwnId $chatJid $originId]
            if {$row ne "" && [dict get $row server_status] eq "pending"} {
                catch {$client muc NoteSubscribedOccupantId $room [$self occupantOf $stanza]}
                return $originId
            }
        }
        set id [xsearch $stanza -get @id]
        if {$id eq ""} { set id $originId }
        set occ [$self occupantOf $stanza]
        if {$occ ne ""} {
            return [if {[$self isMine $room $occ]} {string cat $id}]
        }
        set myNick [$self myNick $room]
        if {$myNick ne "" && [jid resource [xsearch $stanza -get @from]] eq $myNick} {
            return $id
        }
        return ""
    }

    # Whether a room's copy of a message ($chatJid room?join; its reflection
    # or its archive's) is ours: from the room, under our own nick, or our
    # own occupant id where the room vouches for one ($occ, the copy's).
    # Another occupant's copy carrying our origin-id (a hostile room) must
    # not give our row its ids, which mayChange would then let correct or
    # retract it.
    method copyIsOurs {chatJid msgNode occ} {
        if {![IsRoomChatJid $chatJid]
                || [catch {jid bare [xsearch $msgNode -get @from]} fb]} { return 0 }
        regsub {\?join$} $chatJid {} roomBare
        if {[jid norm $fb] ne [jid norm $roomBare]} { return 0 }
        set nick [jid resource [xsearch $msgNode -get @from]]
        set myNick [if {![catch {$self myNick $roomBare} n]} {string cat $n}]
        expr {($myNick ne "" && $nick eq $myNick) || [$self isMine $roomBare $occ]}
    }

    # The own id a room's archived groupchat message from our own occupant
    # gets: its @id (what the live copy's row has, ingestLive), else its
    # origin-id; "" when the room vouches for no occupant ids, ours is not
    # known yet, or the message is someone else's. Only the room's word
    # counts (occupantOf): by nick alone, history may be whoever held it
    # before us (nickIsOurs).
    method archivedOwnId {chatJid msgNode} {
        if {[xsearch $msgNode -get @type] ne "groupchat"} { return "" }
        set occ [$self occupantOf $msgNode]
        if {$occ eq ""} { return "" }
        if {![$self isMine [regsub {\?join$} $chatJid {}] $occ]} { return "" }
        set id [xsearch $msgNode -get @id]
        if {$id eq ""} { set id [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id] }
        return $id
    }

    # The own_id of the send of ours still pending in $chatJid that the
    # stanza's origin-id, or else its id, names; "" when it names none.
    # Only a copy that is ours (copyIsOurs: our nick, or our occupant
    # id): an origin-id is its sender's to choose (XEP-0359 §6), and
    # another occupant's archived message under the same id must not
    # confirm our row with their stanza-id and occupant id. A copy under
    # the nick the pending row went out under is ours too, though we hold
    # another nick now and the room has not vouched for its ids yet (else
    # it would be filed as a second row and RetrySend send the message
    # again).
    method pendingOwnId {chatJid msgNode} {
        # A room with no send of ours pending, as nearly every one is at
        # nearly every result of its walk, is answered without the two
        # row reads below.
        if {![$store hasPendingIn $chatJid]} { return "" }
        set ours [$self copyIsOurs $chatJid $msgNode [$self occupantOf $msgNode]]
        if {!$ours && ![IsRoomChatJid $chatJid]} { return "" }
        set nick [jid resource [xsearch $msgNode -get @from]]
        foreach id [list [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id] \
                [xsearch $msgNode -get @id]] {
            if {$id eq ""} continue
            set row [$store rowByOwnId $chatJid $id]
            if {$row eq "" || [dict get $row server_status] ne "pending"} continue
            if {$ours || ($nick ne "" && [jid resource [dict get $row from_jid]] eq $nick)} {
                return $id
            }
        }
        return ""
    }

    # ---- ours, once the room says so ---------------------------------------

    # A room's archived message that archivedOwnId could not call ours
    # because the room had not vouched for occupant ids yet (its
    # disco#info not in: a gateway still loading answers `wait`) or our
    # own id there was not known yet (the page read before our 110
    # self-presence, or a MUX channel's before its room's join): its
    # archive id, the id it carries and its own id are held
    # (ProvisionalOwn) until both are in (settle), and the
    # row is ours then if the id is ours, as its live copy would have been
    # (else a message written from another client of the account while
    # this one was away would show as someone else's). Where both are
    # in already, a row of ours the archive names again (a page read
    # before, its copy a duplicate now) is made ours (MakeOurs).
    # The nick never decides: only the id the room vouches for does.
    method archivedLater {chatJid serverId msgNode} {
        if {$serverId eq "" || [xsearch $msgNode -get @type] ne "groupchat"} return
        regsub {\?join$} $chatJid {} room
        set raw [stanza_occupant_id $msgNode]
        if {$raw eq ""} return
        set ownId [xsearch $msgNode -get @id]
        if {$ownId eq ""} { set ownId [xsearch $msgNode origin-id -ns urn:xmpp:sid:0 -get @id] }
        if {$ownId eq ""} return
        set occ [$self occupantOf $msgNode]
        set myOcc [if {![catch {$self myOccupant $room} o]} {string cat $o}]
        if {$occ ne "" && [$self isMine $room $occ]} {
            $self MakeOurs $chatJid $serverId $ownId $occ
            return
        }
        if {$occ ne "" && $myOcc ne ""} return
        # A room that answered without the feature vouches for none.
        if {![catch {$client muc RoomInfoOf $room} info] && [dict getdef $info fetched 0]
                && ![$client muc TrustsOccupantId $room]} return
        # Appended in place: a copy of the chat's list held here while the
        # dict took a new one rebuilt up to 3 * MaxProvisionalOwn ids per
        # archived message.
        if {[llength [dict getdef $ProvisionalOwn $chatJid {}]] >= 3 * $::tacky_message::MaxProvisionalOwn} return
        dict lappend ProvisionalOwn $chatJid $serverId $raw $ownId
    }

    # The same for a room's live copy (muc.tcl OnGroupchatMessage: the
    # history its join replays, our other device's message): its row is
    # found by the room's stanza-id on it.
    method replayedLater {chatJid stanza} {
        regsub {\?join$} $chatJid {} room
        foreach sid [xsearch $stanza stanza-id -ns urn:xmpp:sid:0] {
            if {[jid valid [xsearch $sid -get @by]] && [jid matches-bare [xsearch $sid -get @by] $room]} {
                $self archivedLater $chatJid [xsearch $sid -get @id] $stanza
                return
            }
        }
    }

    # The rooms whose ids came in since (the room's disco#info answered,
    # our self-presence, a MUX room's native join): each held message
    # (archivedLater) of a room that vouches for occupant ids now and
    # whose id there is ours becomes ours; one of a room that still waits
    # stays held, one of a room that vouches for none is let go.
    method settle {args} {
        dict for {chatJid held} $ProvisionalOwn {
            regsub {\?join$} $chatJid {} room
            if {[catch {$client muc TrustsOccupantId $room} trusted]} { set trusted 0 }
            if {!$trusted} {
                if {![catch {$client muc RoomInfoOf $room} info] && [dict getdef $info fetched 0]} {
                    dict unset ProvisionalOwn $chatJid
                }
                continue
            }
            set myOcc [if {![catch {$self myOccupant $room} o]} {string cat $o}]
            if {$myOcc eq ""} continue
            dict unset ProvisionalOwn $chatJid
            foreach {serverId occ ownId} $held {
                if {[$self isMine $room $occ]} {
                    $self MakeOurs $chatJid $serverId $ownId $occ
                }
            }
        }
    }

    # The row of a room's archived message $serverId, filed as another's,
    # made ours: own id $ownId and occupant id $occ, outgoing, not unread;
    # the host hears it as a patch of the row (<Edited>) and the chat's
    # tail again. Nothing when no such row is another's, or a row of the
    # chat holds that own id already.
    method MakeOurs {chatJid serverId ownId occ} {
        set ts [$store markArchivedOwn $chatJid $serverId $ownId $occ]
        if {$ts eq ""} return
        jlog debug "MAM: $chatJid's archived '$serverId' is ours by our occupant id"
        $message EmitMessagePatch $chatJid $ts
        $message EmitTail $chatJid
    }
}
# The message module's own procs by their bare names.
namespace eval ::tacky_message_sender { namespace path [list ::tacky_message {*}[namespace path]] }
